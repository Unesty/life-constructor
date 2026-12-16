options gen2
// Model-editable per-turn reminder. The host runs this file before every
// model request and puts its stdout into the system prompt. It lives in the
// model-writable scripts/ sandbox; chat/ sources are read-only. Changes
// apply on the next turn.
[export]
def main {
    print("Use move(code) only for movement/emotion, not for file/identity tasks. ")
    print("Keep chat/context.json valid JSON. run/test logs live under chat/runs; check exit_code and read the log on failure.\n")
}
