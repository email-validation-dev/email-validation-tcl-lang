# Lists: create a job, follow it, start or cancel it, and fetch its results.
#
#   $client bulk create -emails <list> | -file <path> | -content <bytes> ?-content_type -column -has_header -start
#       -webhook_endpoint_id -idempotency_key -request_timeout?
#   $client bulk get | start | cancel <job id> ?-request_timeout?
#   $client bulk wait <job id> ?-interval -timeout -on_progress -request_timeout?
#   $client bulk results <job id> ?-filter -columns -escape_formulas -range -command -request_timeout?
#   $client bulk download <job id> <path> ?-filter -columns -escape_formulas -resume -request_timeout?

namespace eval ::email_validation {}

proc ::email_validation::Bulk {id what words} {
    if {$what eq "create"} { return [CreateJob $id $words] }
    set known [expr {$what in {get start cancel wait results download}}]
    Demand $known "Bulk takes create, get, start, cancel, wait, results or download."
    Demand [llength $words] "Usage: bulk $what jobId ?...?"
    set job_id [lindex $words 0]
    set rest [lrange $words 1 end]
    if {![regexp {\Ajob_[A-Za-z0-9]{22}\Z} $job_id]} {
        Fail invalid_request_error 0 invalid_request \
            "Not a bulk job id (expected job_ followed by 22 letters and digits)."
    }
    switch -- $what {
        get { return [Job $id GET $job_id {} $rest] }
        start { return [Job $id POST $job_id /start $rest] }
        cancel { return [Job $id DELETE $job_id {} $rest] }
        wait { return [WaitForJob $id $job_id $rest] }
        results { return [Results $id $job_id $rest] }
    }
    Demand [llength $rest] "Usage: bulk download jobId path ?-option value ...?"
    return [Download $id $job_id [lindex $rest 0] [lrange $rest 1 end]]
}

proc ::email_validation::CreateJob {id given} {
    set options [Options $given {emails file content content_type column has_header start webhook_endpoint_id
        idempotency_key request_timeout}]
    set sources 0
    foreach name {emails file content} { incr sources [dict exists $options $name] }
    Demand [expr {$sources == 1}] "Pass one of -emails, -file or -content."
    set type [Get $options content_type text/csv]
    Demand [expr {$type in {text/csv text/plain}}] "The content type must be text/csv or text/plain."
    foreach name {has_header start} {
        if {[dict exists $options $name]} { dict set options $name [Truth [dict get $options $name] $name] }
    }
    if {[dict exists $options idempotency_key]} {
        set key [dict get $options idempotency_key]
        Demand [expr {[IsVisible $key] && [string length $key] <= 255}] \
            "The idempotency key must be 1 to 255 visible ASCII characters without spaces."
    } else {
        set key [RandomKey]
    }
    set path /v1/bulk[Query $options {column has_header start webhook_endpoint_id}]
    if {[dict exists $options emails]} {
        set emails [dict get $options emails]
        Demand [expr {![catch {llength $emails}]}] "The emails must be a list."
        set texts {}
        foreach email $emails {
            # a file or a line of addresses is no list of them
            Demand [expr {![regexp {[\n\r]} $email]}] "The emails must be a list with one address in each element."
            lappend texts [JsonString $email "An email"]
        }
        return [Plain [AskObject $id [NewCall POST $path $options key $key content_type application/json \
            body "{\"emails\":\[[join $texts ,]\]}"]]]
    }
    if {[dict exists $options content]} {
        set content [dict get $options content]
        Demand [expr {![regexp {[^\u0000-\u00ff]} $content]}] \
            "The content must be bytes: \[encoding convertto utf-8 \$text\]."
        return [Plain [AskObject $id [NewCall POST $path $options key $key content_type $type transfer 1 \
            body $content]]]
    }
    set file [SafePath [dict get $options file] "The option -file must name a file."]
    # looked at before it is opened: opening a pipe would wait for its writer
    if {[file exists $file] && ![file isfile $file]} {
        Refuse file_error "The file cannot be read: it is not a regular file."
    }
    if {[catch {
        set channel [open $file r]
        close $channel
    } result failure]} { FileFailed "The file cannot be read" $failure }
    return [Plain [AskObject $id [NewCall POST $path $options key $key content_type $type transfer 1 file $file]]]
}

proc ::email_validation::Job {id method job_id suffix given} {
    return [Plain [AskObject $id [NewCall $method /v1/bulk/$job_id$suffix [Options $given {request_timeout}]]]]
}

# Looks at a job until it has ended, and gives it. It also returns when the job is ready with an error_code: it could
# not start and will not go on by itself.
proc ::email_validation::WaitForJob {id job_id given} {
    variable terminal_bulk_job_statuses
    variable bulk_job_statuses
    set options [Options $given {interval timeout on_progress request_timeout}]
    set interval [Seconds [Get $options interval 5]]
    Demand [expr {$interval >= 0}] "The option -interval takes a number of seconds."
    set interval [expr {max(1, $interval)}]
    if {[dict exists $options timeout]} {
        set timeout [Positive [dict get $options timeout] "The timeout must be a positive number of seconds."]
    }
    set call [NewCall GET /v1/bulk/$job_id $options]
    set begin [Clock $id]
    while 1 {
        set found [AskObject $id $call]
        set status [TextField $found status]
        if {[dict exists $options on_progress]} { Caller [dict get $options on_progress] [Plain $found] }
        if {$status in $terminal_bulk_job_statuses
                || ($status eq "ready" && [TextField $found error_code] ne "")} { return [Plain $found] }
        if {[info exists timeout] && [Clock $id] - $begin + $interval > $timeout} {
            # only a status of ours: the answer could quote the key
            if {$status ni $bulk_job_statuses} { set status "in an unknown state" }
            Fail connection_error 0 timeout "Bulk job $job_id is still $status."
        }
        Pause $id $interval
    }
}

# The filter as the API takes it.
proc ::email_validation::FilterText {options} {
    variable statuses
    if {![dict exists $options filter]} { return all }
    set words [dict get $options filter]
    set right [expr {![catch {llength $words} length] && $length > 0}]
    if {$right && $words ne "all"} {
        foreach word $words {
            if {$word ni $statuses} { set right 0 }
        }
    }
    Demand $right "The filter must be \"all\", or a list of one or more statuses."
    return [join $words ,]
}

# The checked options that say which file it is.
proc ::email_validation::Shape {options} {
    if {[dict exists $options filter]} { dict set options filter [FilterText $options] }
    Demand [expr {[Get $options columns original] in {original email_only}}] \
        "The columns must be \"original\" or \"email_only\"."
    if {[dict exists $options escape_formulas]} {
        dict set options escape_formulas [Truth [dict get $options escape_formulas] escape_formulas]
    }
    return $options
}

# The bytes of the results, a CSV file in UTF-8. With -command they are not kept: the command is called with each piece.
proc ::email_validation::Results {id job_id given} {
    set options [Shape [Options $given {filter columns escape_formulas range command request_timeout}]]
    set stream {}
    if {[dict exists $options command]} {
        set stream [list take [list ::email_validation::Caller [dict get $options command]]]
    }
    if {[dict exists $options range]} {
        Demand [IsVisible [dict get $options range]] "The range must be a text such as bytes=0-1048575."
    }
    set range [Get $options range]
    return [lindex [Send $id [ResultsCall $job_id $options $range \
        accept [list ::email_validation::AcceptResults [expr {$range eq "" ? "whole" : "part"}] {}] {*}$stream]] 2]
}

proc ::email_validation::ResultsCall {job_id options range args} {
    return [NewCall GET /v1/bulk/$job_id/results[Query $options {filter columns escape_formulas}] $options \
        media text/csv transfer 1 range $range {*}$args]
}

# Nothing of the body is read before the answer is known to be the file: a company's proxy or a hotel's sign-in page
# answers 200 too. $wanted is whole, part or any.
proc ::email_validation::AcceptResults {wanted next status headers} {
    set type [string tolower [string trim [lindex [split [HeaderOf $headers Content-Type] \;] 0]]]
    if {$type ne "text/csv"} {
        # the header is a stranger's text, so only three types are named
        if {$type eq ""} {
            set type "no content type"
        } elseif {$type ni {text/html text/plain application/json}} {
            set type "another type"
        }
        Unexpected $status $headers "The API answered with something other than CSV (HTTP $status, $type)."
    }
    if {$wanted eq "part" && $status != 206} {
        Fail invalid_request_error $status invalid_request "This download cannot be fetched in parts: use filter\
            \"all\" (or valid, invalid or unknown alone with escape_formulas false) and columns \"original\"\
            with a range." [HeaderOf $headers X-Request-Id]
    }
    if {$wanted eq "whole" && $status == 206} {
        Unexpected $status $headers "The API answered with a part of the file, and the whole was asked for."
    }
    if {$next ne ""} { {*}$next $status $headers }
}
