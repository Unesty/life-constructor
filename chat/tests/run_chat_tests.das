options gen2
// Default `test` tool target. Runs the chat logic self-test without a
// network connection or an Ollama server.
require ../selftest.das

[export]
def main {
    let fails = chat_selftest()
    if (fails == 0) {
        print("CHAT TEST RESULT OK\n")
    } else {
        print("CHAT TEST RESULT FAILED {fails}\n")
    }
}
