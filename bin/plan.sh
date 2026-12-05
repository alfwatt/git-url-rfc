# plan.sh: sourced, with `. "$ROOT/bin/plan.sh"`, by whatever changes the system (the Makefile's
# install, uninstall and orb-setup), so its dry run shows exactly what it would do: it writes each command to a plan, a temp script with
# every path literal and quoted, which a dry run prints, so it can be reviewed and run with sh, and GO=YES runs:
#
#     ROOT                           the folder targets must be in, unless plan_target is given another
#     GO=YES or NO                   set by the caller, from its --go or GO=YES
#     PLAN_NAME                      what the plan and messages are named for, default the script's name
#     PLAN_AGAIN                     how to run it for real, default "run <script> again with --go"
#     plan_init                      start the plan, in $TMPDIR, named for the script
#     plan_target PATH [UNDER]       stop unless PATH is absolute, not /, and inside UNDER (default $ROOT)
#     plan CMD ARG...                add a command, each argument quoted
#     plan_line TEXT                 add a line as is, for redirections and tests, build it with quote
#     quote ARG                      ARG in single quotes, for plan_line
#     plan_finish                    without --go print the plan, with --go run it with sh -e -x

quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

plan_init() {
    PLAN_NAME=${PLAN_NAME:-$(basename "$0" .sh)}
    PLAN=$(mktemp "${TMPDIR:-/tmp}/$PLAN_NAME.XXXXXX") || exit 1
    {
        printf '#!/bin/sh\n'
        printf '# made by %s on %s, %s\n' "$PLAN_NAME" "$(hostname)" "$(date)"
        printf 'set -e\n'
    } > "$PLAN"
}

plan_target() {
    UNDER=${2:-$ROOT}
    case "$1" in
        "" | / | /. | /..) echo "$PLAN_NAME: refusing the target '$1'" >&2; exit 1 ;;
        /*) ;;
        *) echo "$PLAN_NAME: '$1' isn't an absolute path" >&2; exit 1 ;;
    esac
    case "$1" in
        "$UNDER"/*) ;;
        *) echo "$PLAN_NAME: '$1' isn't in $UNDER" >&2; exit 1 ;;
    esac
}

plan() {
    LINE=$1 # the command, a name or path from the script itself
    shift
    for ARG in "$@"; do
        LINE="$LINE $(quote "$ARG")"
    done
    printf '%s\n' "$LINE" >> "$PLAN"
}

plan_line() {
    printf '%s\n' "$1" >> "$PLAN"
}

plan_finish() {
    if [ "$GO" = YES ]; then
        sh -e -x "$PLAN"
    else
        cat "$PLAN"
        printf '\ndry run, nothing changed: review %s, then run it with sh, or %s\n' "$PLAN" \
            "${PLAN_AGAIN:-run $0 again with --go}" >&2
    fi
}
