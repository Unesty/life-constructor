options gen2
// Editable per-turn reminder. The host runs this file before every model
// request and puts its stdout into the system prompt. The model may edit
// this file with the `write` tool; changes apply on the next turn.
[export]
def main {
    print("Use move(code) only for movement/emotion, not for file/identity tasks. ")
    print("Keep chat/context.json valid JSON. run/test logs live under chat/runs; check exit_code and read the log on failure.\n")
}
