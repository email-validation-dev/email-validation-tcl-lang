# The official Tcl SDK of email-validation.org. Start with README.md.
#
# Needs Tcl 8.5 or later and the system's curl program; no other package.

package require Tcl 8.5-

namespace eval ::email_validation {
    namespace export client curl_transport error_info reason_action reason_status sandbox_address sign_webhook \
        verify_webhook

    variable folder [file dirname [file normalize [info script]]]
    variable name
    foreach name {vocabulary errors json hash paths base_url curl client bulk download webhooks} {
        source [file join $folder source $name.tcl]
    }
    unset folder name
}

package provide email_validation $::email_validation::sdk_version
