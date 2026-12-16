options gen2
options persistent_heap
options indenting = 4
// Headless one-turn runner for harness comparisons.  It uses the exact same
// agent loop as the chat window, but no GL, mouth, or TTS:
//   daslang chat/bench_turn.das -- CONFIG.json ROOT "user task"
require daslib/clargs
require ./agent.das

[export]
def main {
    let args <- get_user_args()
    if (length(args) < 3) {
        print("usage: bench_turn.das -- CONFIG.json ROOT TEXT\n")
        return
    }
    let res = agent_turn(args[0], args[1], args[2])
    print("BENCH_OK={res.ok}\n")
    print("BENCH_ERROR={res.error}\n")
    print("BENCH_RESPONSE_BEGIN\n{res.response}\nBENCH_RESPONSE_END\n")
    for (line in res.log_lines) {
        print("BENCH_LOG {line}\n")
    }
    print("BENCH_LOG_LINES={length(res.log_lines)}\n")
    print("BENCH_STATS rounds={res.rounds} model_calls={res.model_calls} tool_calls={res.tool_calls} context_chars={res.context_chars} prompt_tokens={res.prompt_tokens} completion_tokens={res.completion_tokens} total_tokens={res.total_tokens} elapsed_ms={res.elapsed_ms}\n")
}