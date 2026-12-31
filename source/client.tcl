# The client: one address, credits, usage and the state of the service. Lists: bulk.tcl.

namespace eval ::email_validation {
    # of each client: <number>,<setting>
    variable clients
    array set clients {}
    # of each call under way: its number and the name of a value
    variable calls
    array set calls {}
    variable counter 0
    variable longest_answer 10000000
    variable longest_error 1000000
}

# Makes a client and gives its command:
#   $client validate <email> ?-ip_address -timeout -fresh -request_timeout?
#   $client credits | status ?-request_timeout?
#   $client usage ?-from -to -group_by -request_timeout?
#   $client bulk create | get | start | cancel | wait | results | download ...
#   $client destroy
#
# Options: -region us|eu, or -base_url; -timeout seconds; -max_retries; -max_retry_wait seconds; -transport command.
proc ::email_validation::client {api_key args} { Public ::email_validation::NewClient $api_key $args }

proc ::email_validation::NewClient {key given} {
    variable clients
    variable counter
    Demand [IsVisible $key] "An API key is required (no whitespace)."
    # clock and sleep are for the tests of this SDK
    set options [Options $given {region base_url timeout max_retries max_retry_wait transport} {clock sleep}]
    Demand [expr {![dict exists $options region] || ![dict exists $options base_url]}] \
        "Pass a region or a base URL, not both."
    if {[dict exists $options base_url]} {
        set base [CheckedUrl [dict get $options base_url]]
    } else {
        set base [RegionUrl [Get $options region us]]
    }
    set timeout [Positive [Get $options timeout 30] "The timeout must be a positive number of seconds."]
    set retries [Get $options max_retries 2]
    Demand [regexp {^-?[0-9]{1,9}$} $retries] "The option -max_retries takes a whole number."
    scan $retries %d retries
    set wait [Get $options max_retry_wait 10]
    set wait [expr {[string index $wait 0] eq "-" && [Seconds [string range $wait 1 end]] >= 0 ? 0 : [Seconds $wait]}]
    Demand [expr {$wait >= 0}] "The option -max_retry_wait takes a number of seconds."
    set transport [Get $options transport [CurlTransport {}]]
    Demand [expr {![catch {llength $transport} words] && $words > 0}] "The transport must be a command."

    set id [incr counter]
    foreach {name value} [list key $key base $base timeout $timeout retries [expr {max(0, $retries)}] wait $wait \
            transport $transport clock [Get $options clock ::email_validation::Now] \
            sleep [Get $options sleep ::email_validation::Sleep]] {
        set clients($id,$name) $value
    }
    return [interp alias {} ::email_validation::client$id {} ::email_validation::OfClient $id]
}

proc ::email_validation::OfClient {id args} { Public ::email_validation::Dispatch $id $args }

proc ::email_validation::Dispatch {id words} {
    variable clients
    Demand [info exists clients($id,key)] "This client was destroyed."
    set rest [lrange $words 1 end]
    switch -- [lindex $words 0] {
        validate {
            Demand [llength $rest] "Usage: validate email ?-option value ...?"
            return [Validate $id [lindex $rest 0] [lrange $rest 1 end]]
        }
        credits { return [Simple $id /v1/credits $rest] }
        status { return [Simple $id /v1/status $rest] }
        usage { return [Usage $id $rest] }
        bulk { return [Bulk $id [lindex $rest 0] [lrange $rest 1 end]] }
        destroy {
            Demand [expr {[llength $rest] == 0}] "Usage: destroy"
            array unset clients $id,*
            interp alias {} ::email_validation::client$id {}
            return
        }
    }
    Refuse argument_error "A client takes validate, credits, usage, status, bulk or destroy."
}

proc ::email_validation::Now {} { return [expr {[clock milliseconds] / 1000.0}] }

proc ::email_validation::Sleep {seconds} { after [expr {int(ceil($seconds * 1000))}] }

proc ::email_validation::Pause {id seconds} {
    variable clients
    uplevel #0 [concat $clients($id,sleep) [list $seconds]]
}

proc ::email_validation::Clock {id} {
    variable clients
    return [uplevel #0 $clients($id,clock)]
}

# Checks one address. It goes in the body of a POST, never in a URL.
proc ::email_validation::Validate {id email given} {
    set options [Options $given {ip_address timeout fresh request_timeout}]
    set fields [list "\"email\":[JsonString $email {The email}]"]
    if {[dict exists $options ip_address]} {
        lappend fields "\"ip_address\":[JsonString [dict get $options ip_address] {The IP address}]"
    }
    if {[dict exists $options timeout]} {
        set timeout [dict get $options timeout]
        Demand [regexp {^(?:0|-?[1-9][0-9]{0,8})$} $timeout] "The option -timeout takes whole seconds."
        lappend fields "\"timeout\":$timeout"
    }
    if {[dict exists $options fresh]} { lappend fields "\"fresh\":[Truth [dict get $options fresh] fresh]" }
    return [Plain [AskObject $id [NewCall POST /v1/validate $options body "{[join $fields ,]}" \
        content_type application/json]]]
}

proc ::email_validation::Simple {id path given} {
    return [Plain [AskObject $id [NewCall GET $path [Options $given {request_timeout}]]]]
}

proc ::email_validation::Usage {id given} {
    set options [Options $given {from to group_by request_timeout}]
    return [Plain [AskObject $id [NewCall GET /v1/usage[Query $options {from to group_by}] $options]]]
}

# What one call sends. A call with "accept" and "take" streams: its answer goes to the caller as it arrives.
proc ::email_validation::NewCall {method path options args} {
    set timeout {}
    if {[dict exists $options request_timeout]} {
        set timeout [Positive [dict get $options request_timeout] \
            "The request timeout must be a positive number of seconds."]
    }
    return [dict merge [dict create method $method path $path body {} content_type {} media application/json range {} \
        key {} transfer 0 timeout $timeout] $args]
}

# The query of the options that are given, percent-encoded as UTF-8.
proc ::email_validation::Query {options names} {
    set query {}
    foreach name $names {
        if {![dict exists $options $name]} continue
        set value {}
        foreach byte [split [encoding convertto utf-8 [dict get $options $name]] {}] {
            if {[regexp {^[A-Za-z0-9._~-]$} $byte]} {
                append value $byte
            } else {
                scan $byte %c code
                append value [format %%%02X $code]
            }
        }
        append query [expr {$query eq "" ? "?" : "&"}] $name = $value
    }
    return $query
}

# A call whose answer is a JSON object; gives its pair.
proc ::email_validation::AskObject {id call} {
    lassign [Send $id $call] status headers text
    set value [ParseObject $text]
    if {$value eq ""} { Unexpected $status $headers "The API answered with something other than JSON." }
    return $value
}

proc ::email_validation::Unexpected {status headers message} {
    Fail email_validation_error $status unexpected_response $message [HeaderOf $headers X-Request-Id]
}

# Sends a call by the retry rules, and gives the status, the headers and the body. A call that streams gives no body:
# "accept" gets the status and the headers of a 2xx answer before anything of its body and raises for one that is not
# wanted, "take" gets the pieces.
proc ::email_validation::Send {id call} {
    variable calls
    variable counter
    for {set attempt 0} 1 {incr attempt} {
        set number [incr counter]
        set calls($number,begun) 0
        set code [catch { Once $id $call $number } result options]
        set begun $calls($number,begun)
        array unset calls $number,*
        if {$code == 0} { return $result }
        set errorcode [dict get $options -errorcode]
        if {![IsOurs $errorcode] || ($begun && [dict exists $call take])} { return -options $options $result }
        set wait [RetryDelay $id $call [lindex $errorcode 2] $attempt]
        if {$wait < 0} { return -options $options $result }
        Pause $id $wait
    }
}

proc ::email_validation::Once {id call number} {
    variable calls
    variable clients
    foreach name {status thrown endless} { set calls($number,$name) {} }
    set calls($number,text) {}
    set calls($number,headers) {}
    set receive [list ::email_validation::Receive $id $number $call]
    set failed [catch {
        set answer [uplevel #0 [concat $clients($id,transport) [list [RequestOf $id $call $receive]]]]
        if {$calls($number,status) eq ""} {
            {*}$receive [dict get $answer status] [dict get $answer headers] [dict get $answer body]
        }
    } result options]
    if {$calls($number,thrown) ne ""} {
        lassign $calls($number,thrown) result options
        return -options $options $result
    }
    if {$failed && $calls($number,endless) eq ""} {
        # whatever a transport raises can quote the request, the key too: nothing of it is passed on
        set code [dict get $options -errorcode]
        if {[lindex $code 0] eq "EMAIL_VALIDATION" && [lindex $code 1] in {timeout no_curl}} {
            NoAnswer [lindex $code 1]
        }
        NoAnswer unreachable
    }
    set status $calls($number,status)
    if {$status < 200 || $status > 299} {
        if {[dict exists $call refused]} { {*}[dict get $call refused] $status $calls($number,headers) }
        if {$calls($number,endless) ne ""} { set calls($number,text) {} }
        FailAnswer $id $status $calls($number,headers) $calls($number,text)
    }
    return [list $status $calls($number,headers) $calls($number,text)]
}

# Gets an answer from the transport, in one piece or in many; 0 asks it to stop. An error in here is kept for Once: it
# does not go through the transport.
proc ::email_validation::Receive {id number call status headers piece} {
    variable calls
    if {$calls($number,thrown) ne "" || $calls($number,endless) ne ""} { return 0 }
    if {[catch { TakePiece $id $number $call $status $headers $piece } result options]} {
        set calls($number,thrown) [list $result $options]
        return 0
    }
    return [expr {$calls($number,endless) eq ""}]
}

proc ::email_validation::TakePiece {id number call status headers piece} {
    variable calls
    variable longest_answer
    variable longest_error
    if {$calls($number,status) eq ""} {
        if {![string is integer -strict $status] || [llength $headers] % 2} { NoAnswer unreachable }
        set calls($number,headers) [WithoutKey $id $headers]
        set calls($number,status) $status
        if {$status >= 200 && $status <= 299} {
            if {[dict exists $call accept]} { {*}[dict get $call accept] $status $calls($number,headers) }
            set calls($number,begun) 1
        }
    }
    set status $calls($number,status)
    if {$piece eq ""} return
    set good [expr {$status >= 200 && $status <= 299}]
    if {$good && [dict exists $call take]} {
        {*}[dict get $call take] $piece
        return
    }
    if {[string length $calls($number,text)] + [string length $piece] > ($good ? $longest_answer : $longest_error)} {
        if {$good} {
            Unexpected $status $calls($number,headers) "The API's answer is longer than 10,000,000 bytes."
        }
        set calls($number,endless) 1
        return
    }
    append calls($number,text) $piece
}

proc ::email_validation::RequestOf {id call receive} {
    variable clients
    variable sdk_version
    set headers [list Authorization "Bearer $clients($id,key)" Accept [dict get $call media] \
        User-Agent "email-validation-tcl/$sdk_version (sdk)"]
    foreach {name field} {Content-Type content_type Range range Idempotency-Key key} {
        if {[dict get $call $field] ne ""} { lappend headers $name [dict get $call $field] }
    }
    set timeout [dict get $call timeout]
    if {$timeout eq ""} { set timeout $clients($id,timeout) }
    set request [dict create method [dict get $call method] url $clients($id,base)[dict get $call path] \
        headers $headers timeout $timeout transfer [dict get $call transfer] receive $receive]
    if {[dict exists $call file]} {
        dict set request file [dict get $call file]
        if {[catch { file size [dict get $call file] } size]} { set size 0 }
    } else {
        dict set request body [dict get $call body]
        set size [string length [dict get $call body]]
    }
    # what 128 KiB per second take for this many bytes, 4 MiB at most: as much as a system buffers of an upload
    dict set request drain [expr {min($size, 4194304) / 131072.0}]
    return $request
}

# The seconds before the next attempt, or -1 when there is none.
proc ::email_validation::RetryDelay {id call error attempt} {
    variable clients
    if {$attempt >= $clients($id,retries)} { return -1 }
    dict with error {}
    # a second time costs nothing
    set free [expr {[dict get $call method] eq "GET" || [dict get $call key] ne ""}]
    if {$kind eq "connection_error"} {
        return [expr {$free && ![string match "The curl program*" $message] ? [Backoff $attempt] : -1}]
    }
    # 409 with Retry-After: the first upload with this key is still being stored
    set storing [expr {$status == 409 && [dict get $call key] ne "" && $retry_after ne ""}]
    # an answer with our code and a request id of ours has charged nothing; one of a proxy in between does not say
    # whether the API got the request
    set ours [expr {$code ne "unexpected_response" && [string match req_* $request_id]}]
    set busy [expr {$status in {429 503} && $code ne "key_daily_cap" && ($free || $ours)}]
    if {!$storing && !$busy} { return -1 }
    set wait [expr {$retry_after eq "" ? [Backoff $attempt] : $retry_after}]
    return [expr {$wait <= $clients($id,wait) ? $wait : -1}]
}

# min(8, 0.5 x 2^attempt) seconds, the upper half of it at random.
proc ::email_validation::Backoff {attempt} {
    set half [expr {min(8.0, 0.5 * pow(2, min($attempt, 10))) / 2}]
    return [expr {$half + rand() * $half}]
}

# Raises the error of an answer outside 2xx.
proc ::email_validation::FailAnswer {id status headers text} {
    variable error_codes
    set envelope [Field [ParseObject $text] error]
    set code [TextField $envelope code]
    if {$code in $error_codes} {
        set message [TextField $envelope message]
        if {$message eq "" || [QuotesRequest $id $message]} { set message $code }
    } else {
        set code unexpected_response
        set message "Unexpected HTTP $status from the API."
    }
    set request_id [TextField $envelope request_id]
    if {$request_id eq "" || [QuotesRequest $id $request_id]} { set request_id [HeaderOf $headers X-Request-Id] }
    Fail [KindOf $status] $status $code $message $request_id \
        [RetryAfter [HeaderOf $headers Retry-After] [Clock $id]]
}

# Whether a text holds 12 characters of the key in a row, a shorter key as a whole, or an address (an @, or the %40 a
# URL has for it): a proxy in front of the API can repeat the request, and an error's text ends in logs.
proc ::email_validation::QuotesRequest {id text} {
    if {[string first @ $text] >= 0 || [string first %40 $text] >= 0} { return 1 }
    variable clients
    set key $clients($id,key)
    set run [expr {min(12, [string length $key])}]
    for {set at 0} {$at <= [string length $key] - $run} {incr at} {
        if {[string first [string range $key $at [expr {$at + $run - 1}]] $text] >= 0} { return 1 }
    }
    return 0
}

# Without the headers that quote the key or an address: a request id goes into errors.
proc ::email_validation::WithoutKey {id headers} {
    set kept {}
    foreach {name value} $headers {
        if {![QuotesRequest $id $value]} { lappend kept $name $value }
    }
    return $kept
}

# The whole seconds of a Retry-After header, a number or an HTTP date; empty for anything else.
proc ::email_validation::RetryAfter {text now} {
    set text [string trim $text]
    if {[regexp {^[0-9]+$} $text]} {
        set text [string trimleft $text 0]
        if {$text eq ""} { return 0 }
        return [expr {[string length $text] > 15 ? 999999999999999 : $text}]
    }
    set months {Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec}
    set time {([0-9]{2}):([0-9]{2}):([0-9]{2})}
    if {[regexp "^\[A-Z\]\[a-z\]{2}, (\[0-9\]{2}) (\[A-Z\]\[a-z\]{2}) (\[0-9\]{4}) $time GMT\$" \
            $text all day name year hour minute second]} {
        # Sun, 06 Nov 1994 08:49:37 GMT
    } elseif {[regexp "^\[A-Z\]\[a-z\]{5,8}, (\[0-9\]{2})-(\[A-Z\]\[a-z\]{2})-(\[0-9\]{2}) $time GMT\$" \
            $text all day name year hour minute second]} {
        # Sunday, 06-Nov-94 08:49:37 GMT: a year more than 50 years ahead is one of the past
        scan $year %d year
        set this [clock format [expr {int($now)}] -format %Y -gmt 1]
        incr year [expr {$this - $this % 100}]
        if {$year > $this + 50} { incr year -100 }
    } elseif {![regexp "^\[A-Z\]\[a-z\]{2} (\[A-Z\]\[a-z\]{2}) (\[0-9 \]\[0-9\]) $time (\[0-9\]{4})\$" \
            $text all name day hour minute second year]} {
        # not Sun Nov  6 08:49:37 1994 either
        return {}
    }
    set month [expr {[lsearch -exact $months $name] + 1}]
    foreach part {day year hour minute second} { scan [string trim [set $part]] %d $part }
    if {$month == 0 || $day < 1 || $hour > 23 || $minute > 59 || $second > 60} { return {} }
    set leap [expr {($year % 4 == 0 && $year % 100 != 0) || $year % 400 == 0}]
    if {$day > [lindex [list 31 [expr {28 + $leap}] 31 30 31 30 31 31 30 31 30 31] [expr {$month - 1}]]} { return {} }
    # the days since 1970, with years that begin in March
    set y [expr {$month <= 2 ? $year - 1 : $year}]
    set days [expr {365 * $y + $y / 4 - $y / 100 + $y / 400 + (153 * (($month + 9) % 12) + 2) / 5 + $day - 1 - 719468}]
    set date [expr {(($days * 24 + $hour) * 60 + $minute) * 60 + $second}]
    return [expr {max(0, int(ceil($date - $now)))}]
}
