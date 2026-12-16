options gen2
// Legacy reminder location.  It is kept so old configurations keep working,
// but chat/ is a protected source tree: the model's write tool cannot modify
// this file.  New configurations use scripts/reminder.das instead.
[export]
def main {
    print("Use move(code) only for movement/emotion, not for file/identity tasks. ")
    print("Keep chat/context.json valid JSON. run/test logs live under chat/runs; check exit_code and read the log on failure.\n")
}
