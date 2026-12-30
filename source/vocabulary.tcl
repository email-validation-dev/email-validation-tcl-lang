# The words of the API. An answer can hold a word that is not here yet: treat it as you treat unknown.

namespace eval ::email_validation {
    variable sdk_version 1.0.3
    variable default_base_url https://api.email-validation.org
    variable eu_base_url https://api-eu.email-validation.org
    # A check of an address of this domain costs nothing: sandbox_address.
    variable sandbox_domain sandbox.email-validation.org
    # Seconds.
    variable webhook_tolerance 300

    variable statuses {valid invalid catch_all unknown disposable}
    variable reasons [list {*}{
        accepted alias normalized low_engagement high_engagement trusted_catch_all ai_agent role_account
        abuse_linked suppressed trap_pattern spamtrap complainer no_mailbox no_inbound_mail invalid_syntax
        likely_typo no_dns mailbox_full unroutable unspecified catch_all role_catch_all forwarding_domain disposable
        server_unavailable temporary_error greylisted anti_spam_block timeout internal_error
    }]
    variable actions {send send_with_caution remove retry_later}
    variable smtp_providers [list {*}{
        google microsoft yahoo apple zoho proton fastmail gmx yandex mailru amazon mimecast proofpoint barracuda
        other
    }]
    variable bulk_job_statuses {analyzing ready queued running cancelling finalizing completed failed cancelled expired}
    # A job with one of these does not change any more.
    variable terminal_bulk_job_statuses {completed failed cancelled expired}
    variable bulk_job_error_codes [list {*}{
        invalid_csv too_many_rows empty_file email_column_not_found upload_missing pipeline_mismatch missing_results
        internal_error insufficient_credits upstream_capacity account_suspended billing_hold invalid_key
        forbidden_scope key_daily_cap upload_expired
    }]
    # The codes of the API.
    variable error_codes [list {*}{
        invalid_request unauthorized insufficient_credits forbidden forbidden_origin not_found conflict
        length_required payload_too_large rate_limited abuse_throttled key_daily_cap internal_error
        service_unavailable upstream_capacity
    }]
    # The SDK's own codes.
    variable client_error_codes {connection_error timeout unexpected_response}
    variable webhook_events {bulk.completed bulk.failed credits.low credits.expiring webhook.test}

    # The reasons of each status.
    variable reasons_by_status {
        valid {
            accepted alias normalized low_engagement high_engagement trusted_catch_all ai_agent role_account
            abuse_linked suppressed trap_pattern spamtrap complainer
        }
        invalid {no_mailbox no_inbound_mail invalid_syntax likely_typo no_dns mailbox_full unroutable unspecified}
        catch_all {catch_all role_catch_all forwarding_domain}
        unknown {server_unavailable temporary_error greylisted anti_spam_block timeout internal_error}
        disposable {disposable}
    }

    # The status and the action of each reason.
    variable reason_facts {
        accepted {valid send}
        alias {valid send}
        normalized {valid send}
        low_engagement {valid send_with_caution}
        high_engagement {valid send}
        trusted_catch_all {valid send}
        ai_agent {valid send_with_caution}
        role_account {valid send_with_caution}
        abuse_linked {valid remove}
        suppressed {valid remove}
        trap_pattern {valid remove}
        spamtrap {valid remove}
        complainer {valid remove}
        no_mailbox {invalid remove}
        no_inbound_mail {invalid remove}
        invalid_syntax {invalid remove}
        likely_typo {invalid remove}
        no_dns {invalid remove}
        mailbox_full {invalid remove}
        unroutable {invalid remove}
        unspecified {invalid remove}
        catch_all {catch_all send_with_caution}
        role_catch_all {catch_all send_with_caution}
        forwarding_domain {catch_all send_with_caution}
        disposable {disposable remove}
        server_unavailable {unknown retry_later}
        temporary_error {unknown retry_later}
        greylisted {unknown retry_later}
        anti_spam_block {unknown retry_later}
        timeout {unknown retry_later}
        internal_error {unknown retry_later}
    }
}

# The status that goes with a reason; empty for one that is not in the list.
proc ::email_validation::reason_status {reason} { return [lindex [ReasonFacts $reason] 0] }

# The action that goes with a reason; empty for one that is not in the list.
proc ::email_validation::reason_action {reason} { return [lindex [ReasonFacts $reason] 1] }

proc ::email_validation::ReasonFacts {reason} {
    variable reason_facts
    return [expr {[dict exists $reason_facts $reason] ? [dict get $reason_facts $reason] : {}}]
}

# The test address that gives a reason.
proc ::email_validation::sandbox_address {reason} {
    variable sandbox_domain
    return $reason@$sandbox_domain
}
