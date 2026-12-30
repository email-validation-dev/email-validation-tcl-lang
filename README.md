# email-validation.org Tcl SDK

Official Tcl client for the [email-validation.org](https://email-validation.org) API: validate single addresses, read
credits, usage and service status, run bulk jobs (upload, wait, results, download) and verify webhook signatures. It is
plain Tcl for version 8.5 or 8.6: no extra package, only the `curl` program of your system.

It is tested with Tcl 8.5.9 on macOS (curl 8.14.1) and Tcl 8.6.17 on Linux (curl 8.18.0). It has
also checked an address through the live API. Do not use it with Tcl 9 yet: a results file that it downloads there gets
wrong access rights. Make your first call with a test address, which is free.
The SDK is for macOS and Linux. On Windows, use WSL.

Documentation: https://email-validation.org/docs/sdks/tcl/

## Install

Get the release beside your program:

```sh
git clone --depth 1 --branch v1.0.3 https://github.com/email-validation-dev/email-validation-tcl-lang.git
```

Then add its folder to the package path and load the package, as the quick start does.

The SDK sends its requests through the **curl** program of your system, which macOS and most Linux systems have; it
starts `curl`, `env` and `sed` from the `PATH`. Without `curl` a call ends with a `connection_error` that says so.
Webhook checks and the lists of words do not need it.

HTTPS uses the certificate authorities of that curl. A minimal Linux image can lack them: install its `ca-certificates`
package, or every call ends with a `connection_error`. The SDK always checks the server's certificate and its host name.

## Quick start

Save this as `check.tcl` beside the folder, set `EV_API_KEY` and run `tclsh check.tcl`:

```tcl
lappend auto_path [file join [file dirname [info script]] email-validation-tcl-lang]
package require email_validation

set client [email_validation::client $env(EV_API_KEY)]
set result [$client validate accepted@sandbox.email-validation.org]
puts "[dict get $result status] [dict get $result reason] [dict get $result action]" ;# valid accepted send
```

Every result has one of five statuses: `valid`, `invalid`, `catch_all`, `unknown` or `disposable`. Addresses at
`sandbox.email-validation.org` are free and answer with the reason in their local part (`sandbox_address`).

Keep the API key on your server: read it from the environment, never from source code others can read. The examples
below use this `$client`.

## Client options

```tcl
set my_client [email_validation::client $env(EV_API_KEY) -region us -timeout 30 -max_retries 2 -max_retry_wait 10]
```

- `-region`: `eu` for EU data residency: the same API, with addresses validated and stored in the EU. `us`, or no
  region, is the US. Any other text, a blank one too, is refused before anything is sent.
- `-base_url`, in place of a region: `$email_validation::default_base_url` (`https://api.email-validation.org`),
  `$email_validation::eu_base_url` (`https://api-eu.email-validation.org`), or a test server of your own. Only
  `https://` (plain `http://` to `localhost`, `127.0.0.1` or `[::1]` for local testing); a blank one is refused.
- `-timeout` (default 30 seconds) bounds each attempt. A JSON call (validate, credits, a job's status, ...) must finish
  within it: connecting, sending and reading the whole answer. A file upload or a results download is a transfer: it
  fails only when no byte has moved for that long (curl can take some seconds more to see it), or after an hour.
- `-max_retries` (default 2) and `-max_retry_wait` (default 10 seconds): see "Retries, timeouts and cancellation".
- `-transport`: your own HTTP layer, or the built-in one with a file of certificate authorities of your own (see "Bring
  your own HTTP client").

The client is a command. Make it once and use it for every call; `$client destroy` removes it. A missing or malformed
key, a region or base URL that is not allowed, or a timeout that is not positive raises an `argument_error`, whose text
never holds the key.

## Validate an address

```tcl
# the sign-up's IP; the seconds that the API may spend (5 to 15); true: check again instead of reusing a recent result
set failed [catch {
    $client validate accepted@sandbox.email-validation.org -ip_address 203.0.113.7 -timeout 10 -fresh false
} result options]

if {$failed} {
    puts "no answer: accept, and check again later: [dict get [email_validation::error_info $options] code]"
} else {
    switch -- [dict get $result action] {
        send - send_with_caution { puts "accept" }
        remove { puts "refuse: [dict get $result reason]" }
        default {
            # retry_later, or a word newer than this SDK
            puts "no answer for now: accept, and check again later"
        }
    }
}
```

The address is always sent in a POST body, never in a URL. `-timeout` here is the time the API may spend; keep the
client's own a few seconds above it.

A result is a dict with the API's own fields: `dict get $job counts valid` reads a field of a field. True and false are
`true` and `false`, and a fact that the check did not find out (null) is an empty text.

## Credits, usage and status

```tcl
puts "[dict get [$client credits] balance] credits"

foreach day [dict get [$client usage -from 2026-10-01 -to 2026-10-31] items] {
    puts "[dict get $day date] [dict get $day credits_used]"
}
foreach key [dict get [$client usage -group_by key] items] {
    puts "[dict get $key key_id] [dict get $key credits_used]"
}

puts [dict get [$client status] status] ;# operational, degraded or outage
```

## Bulk jobs

```tcl
proc progress {job} { puts [dict get $job status] }

set job [$client bulk create -emails {accepted@sandbox.email-validation.org catch_all@sandbox.email-validation.org}]
set id [dict get $job id]
puts $id

set done [$client bulk wait $id -timeout 3600 -on_progress progress]
if {[dict get $done status] eq "completed"} {
    # all rows, to a file, streamed: mail only the rows whose ev_action is "send"
    $client bulk download $id results.csv
} else {
    # failed, cancelled or expired; or still ready: it could not start, e.g. insufficient_credits
    # (buy credits, then $client bulk start $id)
    error "job $id: [dict get $done status] ([dict get $done error_code])"
}
```

Each block creates one job: copy one of them, not several (every create is a new job, and a job that starts uses
credits). Or from a file (`-file`, or `-content` with its bytes), reviewed before it starts:

```tcl
set job [$client bulk create -file customers.csv -column email -start false]
set id [dict get $job id]

# -start false: the job is analyzed first, and a start before it is ready answers 409. Ask until it is ready.
set end [expr {[clock seconds] + 600}]
while {[dict get $job status] eq "analyzing" && [clock seconds] < $end} {
    after 5000
    set job [$client bulk get $id]
}

if {[dict get $job status] eq "ready"} {
    puts "$id [dict get $job unique_emails] addresses to check"
} else {
    puts "not ready: [dict get $job status]" ;# still analyzing, or failed
}
```

Stop here and look at the number: nothing has started, and nothing is charged yet. Starting a list of your own spends
credits, at most one for each address counted. To start it, use the id printed above:

```tcl
proc progress {job} { puts [dict get $job processed] }

set id job_3Fv8QpL2xM7nC1rT9kW4yB ;# the id printed above
$client bulk start $id
set done [$client bulk wait $id -timeout 3600 -on_progress progress]
if {[dict get $done status] eq "completed"} {
    # to a file, streamed: the best way for a large list
    $client bulk download $id results.csv
}
```

`bulk results` gives the whole file as bytes (UTF-8), up to 10,000,000 bytes. For a larger file use `bulk download`, or
`-command`, which hands the file over piece by piece; both take a filter, the columns or a range:

```tcl
set picked [$client bulk results $job_id -filter {valid catch_all} -columns email_only]
puts "[string length $picked] bytes"

set size 0
proc count {piece} { incr ::size [string length $piece] }
$client bulk results $job_id -command count
puts "$size bytes"

puts "[string length [$client bulk results $job_id -range bytes=0-1048575]] bytes"
```

`encoding convertfrom utf-8` turns the bytes into text. A piece can end in the middle of a line or of a character. A
failure on the way raises an error; it is never taken for the end of the file. `-content` takes bytes too: `encoding
convertto utf-8` makes them from a text. It is always content, never the name of a file.

A job created with `-start false` is analyzed first and then waits in `ready`: call `bulk start` once it is `ready` (a
start while it is still `analyzing` answers `409`), then `bulk wait`, and check the job's status before downloading.
`bulk wait` also returns a job that waits in `ready` with an `error_code` (its start was refused). `bulk cancel` stops a
job.

`bulk download` writes into `<path>.<job id>.<options>.part` beside your file and moves it onto the path once it is
complete, replacing what was there. A download that fails leaves the path as it was and keeps that part file: the next
call goes on from there where the API serves a part of this file (every row, or a single status of `valid`, `invalid` or
`unknown` with `-escape_formulas false`, in the original columns), and starts over otherwise. `-resume false` always
starts over. Only you can read a new file, and a symbolic link at the path stays, its target is replaced. The call
returns the size of the file.

Run one download for each path at a time, in a folder that only you can write to: Tcl cannot open a file and refuse a
link in one step, so the part file is checked just before and after it is opened. After "The partial download does not
match the result file." call `bulk download` again with `-resume false`. Part files that are left over hold result rows:
delete them when you no longer need them.

Only an answer that says it is CSV is taken as a file, so the sign-in page of a hotel network never replaces your
results. A `-range` that the API answers with the whole file (`200`) is refused.

## Handle errors

A failed call raises an error. `email_validation::error_info` turns the options that `catch` gives into a dict with
`kind`, `status` (0 when no answer arrived), `code`, `message`, `request_id` and `retry_after` (whole seconds, or
empty). Branch on the kind or the code, never on the message. The error code of Tcl is a list that begins with
`EMAIL_VALIDATION` and the kind. For an error that is not of this SDK the kind is empty.

```tcl
if {[catch { $client validate accepted@sandbox.email-validation.org } result options]} {
    set error [email_validation::error_info $options]
    switch -- [dict get $error kind] {
        insufficient_credits_error { puts "Buy credits; nothing was charged." }
        rate_limit_error {
            set wait [dict get $error retry_after]
            if {$wait eq ""} { set wait "a few" }
            puts "Too many calls. Wait $wait seconds."
        }
        connection_error { puts "No answer: [dict get $error code]" }
        default { puts $result }
    }
} else {
    puts [dict get $result status]
}
```

Kinds: `invalid_request_error` (400, 411, 413 and other 4xx), `authentication_error` (401), `insufficient_credits_error`
(402), `permission_denied_error` (403), `not_found_error` (404), `conflict_error` (409), `rate_limit_error` (429),
`service_unavailable_error` (503), `server_error` (500, other 5xx, a redirect), `connection_error` (no answer, or a
certificate that was refused: code `connection_error` or `timeout`) and `email_validation_error` (an answer that is not
what the API sends: code `unexpected_response`). An argument of the wrong shape, such as an empty results filter, raises
an `argument_error` before anything is sent, and so do a missing or malformed key, a region or base URL that is not
allowed and a timeout that is not positive, when the client is made. A malformed job id is an `invalid_request_error`
with status 0, also unsent. A file of yours that cannot be read or written raises a `file_error`.

## Retries, timeouts and cancellation

- A `429` or `503` of our API is never charged, so it is retried for every call (except `key_daily_cap`, which resets
  the next day), after its `Retry-After` (seconds or an HTTP date) or else a backoff with jitter (0.25 to 0.5 s, then
  0.5 to 1 s, doubling up to 4 to 8 s), at most `-max_retries` times and only when the wait is at most
  `-max_retry_wait`.
- A `429` or `503` without our error code and request id can come from a proxy after our API got the request. After one,
  as after no answer at all (network failure or timeout), only a GET or a bulk create is retried. A validate, a bulk
  start or cancel may already have been charged or applied, so it is never sent twice.
- Nothing else is retried (other 4xx, 500, 502, 504).
- A bulk create sends an `Idempotency-Key`, the same on every attempt of one call, so a list whose answer was lost is
  sent again and still makes one job, charged once. That key is random and ends with the call. **If your program may run
  twice** (a cron job, a queue, a restart), pass your own `-idempotency_key`, the same for the same list, such as the
  SHA-256 of the file: within 24 hours the API answers with the first job, also when that one failed or was canceled.
  The API does not compare the content: another list of the same size under the same key gets the first job. The same
  key with another size, type or option is a `conflict_error`. A conflict with a `Retry-After` means the first upload is
  still being stored: look for its job before you send the list without that key.
- A bulk upload that still ends in a timeout or connection error may have created the job (and, unless `-start` was
  `false`, charged it). Call it again with the same key of your own; without one, look first under **Bulk lists** in the
  dashboard (`/app/bulk/`, where an API job is an "Untitled list" with its upload time). A webhook cannot tell you: an
  API job sends `bulk.completed` or `bulk.failed` only to the endpoint passed as `-webhook_endpoint_id`, and only when
  it ends.
- Every call takes a `-request_timeout` in place of the client's `-timeout`.
- A call cannot be canceled from outside: it blocks until it ends, events such as `after` scripts do not run meanwhile,
  and the timeouts bound it.

```tcl
puts [dict get [$client credits -request_timeout 5] balance] ;# another timeout for one call
```

For a large upload the timeout allows up to 32 seconds more, for bytes that still sit in the system's buffers. For many
addresses use a bulk job, not many calls.

## Verify webhooks

```tcl
# payload: the bytes of the request body exactly as received, before any JSON package read it
# headers: a list of names and values, the names in any case
proc handle {payload headers} {
    if {[catch { email_validation::verify_webhook $payload $headers $::env(EV_WEBHOOK_SECRET) } event]} {
        puts $event
        return 400
    }
    switch -- [dict get $event type] {
        bulk.completed - bulk.failed { puts "[dict get $event data job_id] has ended" }
        credits.low { puts "[dict get $event data balance] credits left" }
        default {
            # "Send test" in the dashboard, or a newer event
        }
    }
    return 204
}
```

A failed check raises a `webhook_verification_error` whose text is a fixed one. The timestamp may be at most 300 seconds
(`$email_validation::webhook_tolerance`) from now; `-tolerance` after the secret sets another. Retries reuse the
`webhook-id` header: deduplicate on it, and answer 2xx quickly. `email_validation::sign_webhook message_id timestamp
payload secret` signs a body to test your endpoint locally.

## Constants

```tcl
puts $email_validation::statuses                          ;# valid invalid catch_all unknown disposable
puts [dict get $email_validation::reasons_by_status valid] ;# accepted alias and the other reasons of valid
puts [email_validation::reason_status no_mailbox]         ;# invalid
puts [email_validation::reason_action no_mailbox]         ;# remove
puts [email_validation::sandbox_address catch_all]        ;# catch_all@sandbox.email-validation.org
```

Also `reasons`, `actions`, `smtp_providers`, `bulk_job_statuses`, `terminal_bulk_job_statuses`, `bulk_job_error_codes`,
`error_codes`, `client_error_codes`, `webhook_events`, `default_base_url`, `eu_base_url`, `sandbox_domain`,
`webhook_tolerance` and `sdk_version`, all in the namespace `email_validation`.

## Bring your own HTTP client

A transport is a command that gets a request and returns the answer, for example on another HTTP package or for tests:

```tcl
# a transport for your tests, which sends nothing
proc fake {request} {
    return [dict create status 200 headers {Content-Type application/json} \
        body {{"balance": 5, "debt": 0, "pending": 0, "lots": []}}]
}
set test_client [email_validation::client test -transport fake]
puts [dict get [$test_client credits] balance] ;# 5
```

The request is a dict with `method`, `url`, `headers` (a list of names and values), `body` or `file` (the name of a file
whose bytes are the body), `timeout`, `transfer` (true for a file upload and results), `drain` (more seconds while an
upload may still sit in buffers) and `receive`, for a transport that hands the body over as it arrives; one that ignores
`receive` gives the whole body in its answer. Pass the answer's `Content-Type` on: results without `text/csv` are
refused. When no answer arrived, raise an error, with the error code `{EMAIL_VALIDATION timeout}` when the time was up.
The SDK does the retries. It cannot stop a transport of your own that hangs, so honor `timeout`. Such a transport must
check the server's certificate and host name, never follow redirects (the key must not travel to another host), never
retry by itself, and use a fresh connection for each request.

The built-in one is `email_validation::curl_transport`: HTTP/1.1 through curl, with TLS 1.2 or later, a new connection
for each attempt and no redirects. It reads no `.curlrc` and uses no proxy, whatever the environment says. The key and
the addresses go to curl through a pipe, never as an argument. A long or binary body goes through a private temporary
file (in `TMPDIR`, or `/tmp`) that is deleted after the attempt. For certificate authorities of your own, pass
`-transport [email_validation::curl_transport -cafile /path/to/ca.pem]`; `-curl` names another curl program.

## Privacy

The API key travels only in the `Authorization` header: never in a URL, a log line, a program's arguments or an error
message. A server's message or request id that quotes the key is left out of the error; the error's code stands in for
such a message. Checked addresses and file contents are never in an error's message. Tcl's own trace (`errorInfo`) shows
the line of your program that made the call; a call made from a list (`eval`, `after`, `uplevel`) shows its arguments
there, an address too. The SDK writes nothing to standard output and has no telemetry.

## Licence

MIT, see LICENSE.
