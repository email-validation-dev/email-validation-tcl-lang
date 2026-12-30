# Webhook signatures (the Standard Webhooks scheme): HMAC-SHA256 over "<id>.<timestamp>.<raw body>".

namespace eval ::email_validation {}

# Checks that a delivery is genuine and recent, and gives its event: a dict with type, timestamp and data.
#
# payload is the request's body exactly as it came, in bytes; headers a flat list or a dict of names (in any case) and
# values; secret the endpoint's (whsec_...). -tolerance is how many seconds the timestamp may be from now, -now the
# seconds since 1970, for your own tests.
#
# A delivery that is sent again keeps its webhook-id: use it to handle each event once.
proc ::email_validation::verify_webhook {payload headers secret args} {
    Public ::email_validation::VerifyWebhook $payload $headers $secret $args
}

# The webhook-signature value of a payload, for your own tests.
proc ::email_validation::sign_webhook {message_id timestamp payload secret} {
    Public ::email_validation::SignWebhook $message_id $timestamp $payload $secret
}

proc ::email_validation::Trust {right message} {
    if {!$right} { Refuse webhook_verification_error $message }
}

proc ::email_validation::VerifyWebhook {payload headers secret given} {
    variable webhook_tolerance
    set options [Options $given {tolerance now}]
    set tolerance [Seconds [Get $options tolerance $webhook_tolerance]]
    Demand [expr {$tolerance >= 0}] "The option -tolerance takes a number of seconds."
    set now [clock seconds]
    if {[dict exists $options now]} {
        Demand [regexp {^[0-9]{1,12}$} [dict get $options now]] "The option -now takes seconds since 1970."
        scan [dict get $options now] %ld now
    }
    Demand [expr {![catch {llength $headers} length] && $length % 2 == 0}] \
        "The headers must be a list of names and values."
    foreach name {id timestamp signature} { set $name {} }
    foreach {name value} $headers {
        switch -- [string tolower $name] {
            webhook-id { lappend id $value }
            webhook-timestamp { lappend timestamp $value }
            webhook-signature { lappend signature $value }
        }
    }
    foreach name {id timestamp signature} { set $name [join [set $name] " "] }
    Trust [expr {$id ne "" && $timestamp ne "" && $signature ne ""}] "Missing webhook headers."
    Trust [regexp {\A[0-9]{1,12}\Z} $timestamp] "Invalid webhook timestamp."
    scan $timestamp %ld time
    Trust [expr {abs($now - $time) <= $tolerance}] "Webhook timestamp is outside the allowed tolerance."

    set expected [Signature $secret $id $timestamp $payload]
    set matched 0
    foreach entry [split $signature " \t"] {
        # a server that joins repeated headers with ", " leaves a comma behind
        regsub {,$} $entry {} entry
        if {[string range $entry 0 2] eq "v1," && [IsSame [DecodeBase64 [string range $entry 3 end]] $expected]} {
            set matched 1
        }
    }
    Trust $matched "No webhook signature matched."
    set event [ParseObject $payload]
    Trust [expr {$event ne ""}] "The webhook body is not JSON."
    return [Plain $event]
}

proc ::email_validation::SignWebhook {message_id timestamp payload secret} {
    return v1,[EncodeBase64 [Signature $secret $message_id $timestamp $payload]]
}

proc ::email_validation::Signature {secret id timestamp payload} {
    Trust [expr {$secret ne ""}] "Missing webhook secret."
    regsub {^whsec_} $secret {} text
    set key [DecodeBase64 $text]
    Trust [expr {$key ne ""}] "The webhook secret is not valid (expected whsec_ followed by base64)."
    Demand [expr {![regexp {[^\u0000-\u00ff]} $payload]}] \
        "The payload must be the bytes of the request: read it from a binary channel."
    return [Hmac $key [encoding convertto utf-8 $id].$timestamp.$payload]
}
