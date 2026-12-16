# shellcheck shell=sh
# A data file of bin/agent-guard, which sources it: comments and quoted
# assignments only (tests/lib-files.sh). The last line names its release.

# doctor's settings section: what doctor itself reads in its own environment.
# Fields: name, kind, default, accepted spellings (comma-separated; mirrors the
# accepted-values table of docs/configuration.md). A value is printed only when
# it is an accepted spelling or a plain number; a path or URL prints as "set"
# and anything unrecognized is never echoed. Kinds: mode (always listed),
# enum, list, number (accepted = min-max), helper, path, deprecated (accepted =
# what is deprecated). The deprecated entries are the ones whose warning
# period runs now; drop each one when its setting is removed.
DOCTOR_SETTINGS='INFRA_FAILURE_MODE mode unset open,closed
PROMPT_GUARD_MODE mode block block,warn,off,mask
OUTPUT_REDACT mode mask mask,off
DENY_READ_MODE mode block block,mask
PII_HOOK_MODE mode off off,block,mask
WRITE_SECRET_MODE mode block block,rewrite,suggest
LOG_MODE mode on on,off
SESSION_ROLE enum unset review
COMMAND_WRAPPING enum on on,off,OFF,0,false,FALSE,no,NO
KEY_NAME_REDACT enum off off,on
TRACKED_FILE_EXCEPTION enum on on,off
KNOWN_VALUE_REDACT enum on on,off
SCAN_CACHE enum on on,off
RELEASE_CHECK enum on on,off
CODEX_TRUST_CHECK enum on on,off
EXPERIMENTAL_REDACTOR enum rust rust,shell
PII_PROVIDER enum regex regex,http,pleno
PII_LANGUAGE enum en en,ja
PII_SKIP list unset EMAIL,PHONE,IP_ADDRESS
SCAN_INPUT_MAX_BYTES number 10485760 10485760-999999999999999999
PII_TIMEOUT_SECONDS number 30 1-
GITLEAKS_HELPER_IDLE_SECONDS number 600 1-86400
GITLEAKS_HELPER_MAX_RSS_MIB number 160 96-4096
GITLEAKS_HELPER helper unset -
DENY_READ_PATHS path bundled -
DENY_BASH_PATTERNS path bundled -
GITLEAKS_CONFIG path bundled -
MASK_DENY_VALUES path unset -
GITLEAKS_BIN path unset -
GITLEAKS_BIN_DIR path unset -
RUST_CORE_BIN path unset -
PII_REDACT_URL path unset -
GITLEAKS_HELPER_TRACE path unset -
BIN path unset -
BIN_DIR deprecated - gitleaks-dir
GITLEAKS_CHECKSUMS_URL deprecated - outside-tests
REPO deprecated - outside-tests
PII_HOOK_REQUEST deprecated - internal'
AG_LIB_VERSION=3.21.3
