# Changelog

All notable changes to the Tcl SDK (`email_validation`). The format follows [Keep a
Changelog](https://keepachangelog.com/en/1.1.0/) and the SDK uses [Semantic Versioning](https://semver.org/): a new
vocabulary value, option or operation is a minor release; a removed or renamed public name is a major one.

## [1.0.4] - 2026-12-31

### Security

- Security fixes. Please update to 1.0.4.

## [1.0.3] - 2026-12-30

### Changed

- The README says Tcl 8.5 or 8.6: do not use Tcl 9 yet, where a downloaded results file gets wrong access rights. Its
  first bulk example waits for the job, saves the results and stops with an error when the job did not complete. Only
  the version number changes in the code.

## [1.0.2] - 2026-12-30

### Changed

- The README says where the SDK runs: macOS and Linux; on Windows, use WSL. Only the version number changes in the code.

## [1.0.1] - 2026-12-28

### Fixed

- Security fixes. Please update to 1.0.1.

## [1.0.0] - 2026-12-27

The first version. Tested with Tcl 8.5.9 on macOS (curl
8.14.1) and Tcl 8.6.17 on Linux (curl 8.18.0). It needs Tcl 8.5 or later and the system's `curl` program, and no other
package.

### Added

- `email_validation::client` with `validate`, `credits`, `usage` and `status`.
- `bulk create` from a list, a file or its content, `bulk get`, `bulk start`, `bulk cancel`, `bulk wait`, `bulk results`
  and `bulk download`, which goes on where an earlier call was cut.
- A kind for each failure, read with `email_validation::error_info`.
- `verify_webhook` and `sign_webhook` (the Standard Webhooks scheme).
- The API's words as lists: `statuses`, `reasons`, `actions` and more.
- The server's certificate and host name are always checked, and redirects are never followed.
- `-region` takes `us` or `eu`; a blank or any other text is refused.
- A bulk create sends an `Idempotency-Key`, the same on every attempt of one call, so a list sent again after a lost
  answer makes one job and is charged once. It is retried after a network failure or a timeout, and after a `409` with
  `Retry-After` (the first upload is still being stored). `-idempotency_key` sets your own key, for a program that may
  run twice.
- A `429` or `503` that is not our own answer, such as a proxy's page, never sends a check, a start or a cancel again.
- A transport is a command, so you can bring your own HTTP client.
