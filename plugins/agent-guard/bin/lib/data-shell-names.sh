# shellcheck shell=sh
# A data file of bin/agent-guard, which sources it: comments and quoted
# assignments only (tests/lib-files.sh). The last line names its release.

# Variables a shell sets itself or ties to another one: their value in the
# hook's environment says nothing about the value a command sees.
SHELL_SET_VARIABLES_ERE='^(_|REPLY|MAPFILE|OPTARG|OPTIND|OPTERR|COPROC.*|BASH.*|PWD|OLDPWD|MATCH|MBEGIN|MEND|LINENO|RANDOM|SRANDOM|SECONDS|EPOCH.*|PPID|UID|EUID|GID|EGID|GROUPS|HOSTNAME|HOSTTYPE|OSTYPE|MACHTYPE|SHLVL|HISTCMD|FUNCNAME|PIPESTATUS|COLUMNS|LINES|ARGV|ARGC|STATUS|ERRNO|PATH|CDPATH|FPATH|MANPATH|MODULE_PATH|PSVAR|HOME|IFS|ZSH.*|TRY_BLOCK_.*|TTYIDLE|SIGNALS|COMP_.*|READLINE_.*|HISTFILE|PS[0-4])$'
# More that a shell sets when it starts, and the two default_word_mark sets
# for its own reading.
SHELL_STARTUP_VARIABLES_ERE='^(DIRSTACK|SHELL|SHELLOPTS|TERM|POSIXLY_CORRECT|CPUTYPE|FIGNORE|FUNCNEST|HISTCHARS|HISTSIZE|HOST|KEYBOARD_HACK|KEYTIMEOUT|LISTMAX|LOGNAME|MAILCHECK|MAILPATH|NULLCMD|READNULLCMD|PROMPT[2-4]?|SAVEHIST|SPROMPT|TIMEFMT|TMPPREFIX|TTY|USERNAME|VENDOR|WATCH|WORDCHARS|ENV|FCEDIT|JOBMAX|TMOUT|KSH_VERSION|LC_ALL|DW_CMD)$'
# The builtins of bash, zsh, ksh and dash that are no inert command: one may
# assign a variable its arguments name, or run code, in the shell itself.
SHELL_BUILTIN_NAMES_ERE='^(alarm|alias|autoload|bg|bind|bindkey|break|builtin|bye|caller|chdir|command|compadd|comparguments|compcall|compctl|compdescribe|compfiles|compgen|compgroups|complete|compopt|compquote|compset|comptags|comptry|compvalues|continue|declare|dirs|disable|disown|echotc|echoti|emulate|enable|enum|eval|exec|exit|export|fc|fg|float|functions|getln|getopts|hash|help|hist|history|integer|jobs|kill|let|limit|local|log|login|logout|mapfile|nameref|newgrp|noglob|popd|print|printf|private|pushd|pushln|r|read|readarray|readonly|rehash|return|sched|set|setopt|shift|shopt|source|suspend|test|times|trap|ttyctl|type|typeset|ulimit|umask|unalias|unfunction|unhash|unlimit|unset|unsetopt|vared|vmap|vpath|wait|whence|where|which|zcompile|zformat|zle|zmodload|zparseopts|zregexparse|zstyle)$'
AG_LIB_VERSION=3.17.4
