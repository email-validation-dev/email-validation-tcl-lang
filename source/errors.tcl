# What a call raises. No text here ever holds your key or an address: a wrong argument is named, never repeated.
#
# The error code is a list: EMAIL_VALIDATION, the kind, and a dict with kind, status, code, message, request_id and
# retry_after. error_info gives that dict.

namespace eval ::email_validation {}

# The dict of an error, from the options that catch or try gives. For an error that is not of this package the kind is
# empty.
proc ::email_validation::error_info {options} {
    if {![catch {dict get $options -errorcode} code] && [IsOurs $code]} { return [lindex $code 2] }
    return [dict create kind {} status 0 code {} message {} request_id {} retry_after {}]
}

proc ::email_validation::IsOurs {errorcode} {
    return [expr {![catch {llength $errorcode} length] && $length == 3 && [lindex $errorcode 0] eq "EMAIL_VALIDATION"}]
}

# Raises an error of the API, of the connection or of an answer.
proc ::email_validation::Fail {kind status code message {request_id {}} {retry_after {}}} {
    set text "$kind (status $status, code $code"
    if {$request_id ne ""} { append text ", request id $request_id" }
    append text "): $message"
    return -code error -errorcode [list EMAIL_VALIDATION $kind [dict create kind $kind status $status code $code \
        message $message request_id $request_id retry_after $retry_after]] $text
}

# An error without an answer: argument_error, webhook_verification_error or file_error.
proc ::email_validation::Refuse {kind message} {
    return -code error -errorcode [list EMAIL_VALIDATION $kind [dict create kind $kind status 0 code $kind \
        message $message request_id {} retry_after {}]] $message
}

proc ::email_validation::Demand {right message} {
    if {!$right} { Refuse argument_error $message }
}

proc ::email_validation::KindOf {status} {
    switch -- $status {
        401 { return authentication_error }
        402 { return insufficient_credits_error }
        403 { return permission_denied_error }
        404 { return not_found_error }
        409 { return conflict_error }
        429 { return rate_limit_error }
        503 { return service_unavailable_error }
    }
    return [expr {$status >= 400 && $status < 500 ? "invalid_request_error" : "server_error"}]
}

proc ::email_validation::NoAnswer {why} {
    switch -- $why {
        timeout { Fail connection_error 0 timeout "The request timed out." }
        no_curl {
            Fail connection_error 0 connection_error \
                "The curl program could not be found or started, or it is too old. The SDK needs it: README.md."
        }
    }
    Fail connection_error 0 connection_error "The API could not be reached."
}

# Runs what a public command does. An error leaves with its text alone: the trace that Tcl keeps of an error repeats the
# arguments of each command, and so the key and the address. From Tcl 8.6 on -errorstack does so too.
# A call that ends well leaves nothing behind of an attempt that failed.
proc ::email_validation::Public {args} {
    set before {}
    foreach name {::errorInfo ::errorCode} {
        if {[info exists $name]} { lappend before $name [set $name] }
    }
    if {![catch {uplevel #0 $args} result options]} {
        Forget
        foreach {name value} $before { set $name $value }
        return $result
    }
    set code [dict get $options -errorcode]
    if {[lindex $code 0] eq "EMAIL_VALIDATION_CALLER"} {
        # an error of the caller's own command goes through as it was raised
        lassign $code tag result options
        dict set options -level 2
        # but for the arguments of its procedures: the SDK gave it the rows of a list
        dict set options -errorstack {}
        return -options $options $result
    }
    if {![IsOurs $code]} {
        # not foreseen: Tcl's own words can quote a value
        set result "The SDK failed: an error that it does not know."
        set code [list EMAIL_VALIDATION email_validation_error [dict create kind email_validation_error status 0 \
            code unexpected_error message $result request_id {} retry_after {}]]
    }
    return -level 2 -code error -errorcode $code -errorinfo $result -errorstack {} $result
}

# Puts an empty error in the place of the last one, which Tcl keeps: errorInfo, and from 8.6 on "info errorstack".
proc ::email_validation::Forget {} {
    catch { return -level 0 -code error -errorcode NONE -errorinfo " " -errorstack {} {} }
}

# Runs a command of the caller. Its error is wrapped, for Public to give back as it was. The arguments go by a variable:
# Tcl's trace quotes a command that failed, and result rows must not stand there.
proc ::email_validation::Caller {command args} {
    variable for_caller
    set for_caller $args
    set code [catch {uplevel #0 [concat $command {{*}$::email_validation::for_caller}]} result options]
    set for_caller {}
    if {$code == 1} {
        return -code error -errorcode [list EMAIL_VALIDATION_CALLER $result $options] "The caller's command failed."
    }
    return $result
}

# The options of a call as a dict without the dashes. A wrong name is not repeated: it could be a value.
proc ::email_validation::Options {given known {hidden {}}} {
    set names {}
    foreach name $known { lappend names -$name }
    Demand [expr {[llength $given] % 2 == 0}] "Options come in pairs of a name and a value: [join $names {, }]."
    set options [dict create]
    foreach {name value} $given {
        Demand [expr {[string index $name 0] eq "-" && [string range $name 1 end] in [concat $known $hidden]}] \
            "Unknown option. This call takes [join $names {, }]."
        dict set options [string range $name 1 end] $value
    }
    return $options
}

proc ::email_validation::Get {options name {default {}}} {
    # no expr here or in TextField: it would turn a text such as 010 or 1e3 into a number
    if {[dict exists $options $name]} { return [dict get $options $name] }
    return $default
}

# A decimal number of seconds, or -1 for anything else: Tcl itself would read 010 as octal and take Inf.
proc ::email_validation::Seconds {text} {
    if {![regexp {^[+]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]+)?$} $text]} { return -1 }
    if {[scan $text %f number] != 1 || $number > 1e300} { return -1 }
    return [expr {min($number, 1e9)}]
}

proc ::email_validation::Positive {text message} {
    set number [Seconds $text]
    Demand [expr {$number > 0}] $message
    return $number
}

proc ::email_validation::Truth {text option} {
    Demand [string is boolean -strict $text] "The option -$option takes true or false."
    return [expr {$text ? "true" : "false"}]
}

proc ::email_validation::IsVisible {text} {
    return [regexp {\A[!-~]+\Z} $text]
}
