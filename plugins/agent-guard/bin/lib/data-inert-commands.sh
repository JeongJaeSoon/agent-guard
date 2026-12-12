# shellcheck shell=sh
# A data file of bin/agent-guard, which sources it: comments and quoted
# assignments only (tests/lib-files.sh). The last line names its release.

# The commands message_value_records and search_operand_spans accept before a
# later command name, and literal_consumers_inert accepts as text consumers:
# none of them can rebind a name (no builtin that assigns, no loop variable)
# or write a file a PATH entry resolves it to. All three prepend
# AWK_INERT_COMMAND and pass the list and path_entries_absolute to awk as
# -v inert_names and -v cd_ok="1"; it holds no backslash, so -v escape
# processing leaves it unchanged. cd qualifies only while path_entries_absolute
# holds, and an awk program given neither variable finds no command inert.
INERT_SEGMENT_COMMANDS_ERE='^(grep|egrep|fgrep|ls|cat|head|tail|wc|cut|tr|echo|true|false|pwd|cd|jq|diff|comm|basename|dirname|date|sleep)$'
AG_LIB_VERSION=3.20.1
