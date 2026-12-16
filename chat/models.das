options gen2
options rtti
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - model-tag discovery.
//
// The configured `model` must be copied from the server's own model list,
// not guessed from a marketing name. `./chat.sh -- --models` prints the
// exact tags and tells whether `chat/config.json` matches one of them.
// Ollama's native /api/tags endpoint is preferred; the OpenAI-compatible
// /models endpoint is the fallback (and the default for other providers).
// ------------------------------------------------------------------------
require daslib/fio
require daslib/json_boost
require daslib/strings_boost
require openai/openai_chat
require openai/openai_models
require ./config.das

struct ModelList {
    ok : bool = false
    models : array<string>
    error : string = ""
}

struct private OllamaTag {
    name : string
    model : string
}

struct private OllamaTags {
    models : array<OllamaTag>
}

def private models_strip_suffix(value, suffix : string) : string {
    var s = value
    let n = length(s)
    let sn = length(suffix)
    if (n >= sn && slice(s, n - sn, n) == suffix) {
        return slice(s, 0, n - sn)
    }
    return s
}

def models_ollama_root(base_url : string) : string {
    var root = base_url
    if (ends_with(root, "/")) {
        root = slice(root, 0, length(root) - 1)
    }
    root = models_strip_suffix(root, "/v1")
    return root
}

def models_parse_ollama(text : string; var error : string&) : array<string> {
    var tags : array<string>
    var parsed : OllamaTags
    if (!sscan_json(text, parsed)) {
        error = "cannot decode Ollama /api/tags"
        return <- tags
    }
    for (item in parsed.models) {
        let tag = empty(item.name) ? item.model : item.name
        if (!empty(tag)) {
            tags |> push(tag)
        }
    }
    error = ""
    return <- tags
}

def private models_from_openai(cfg : ChatConfig) : ModelList {
    var result = ModelList()
    let client = OpenAIClient(
        base_url = cfg.base_url,
        api_key = cfg.api_key,
        timeout_seconds = cfg.timeout_seconds,
        default_model = cfg.model)
    let res = list_models(client)
    if (!res.ok) {
        result.error = "{res.error.kind} {res.error.status}: {res.error.message}"
        return <- result
    }
    for (m in res.models) {
        result.models |> push(m.id)
    }
    result.ok = true
    return <- result
}

def models_discover(cfg : ChatConfig) : ModelList {
    //! Ask the configured server for its exact model tags.
    var result = ModelList()
    var native_error = ""
    if (cfg.provider == "ollama") {
        let root = models_ollama_root(cfg.base_url)
        let client = OpenAIClient(
            base_url = root,
            api_key = cfg.api_key,
            timeout_seconds = cfg.timeout_seconds)
        let response = get_json(client, "/api/tags")
        if (response.ok) {
            var parse_error : string
            result.models <- models_parse_ollama(response.body, parse_error)
            if (empty(parse_error)) {
                result.ok = true
                return <- result
            }
            native_error = parse_error
        } else {
            native_error = "{response.error.kind} {response.error.status}: {response.error.message}"
        }
    }
    let fallback = models_from_openai(cfg)
    if (fallback.ok) return <- clone(fallback)
    result.error = empty(native_error) ? fallback.error : "ollama: {native_error}; openai: {fallback.error}"
    return <- result
}

def models_has(models : array<string>; tag : string) : bool {
    for (m in models) {
        if (m == tag) return true
    }
    return false
}

def chat_models_report(config_path : string) : int {
    var cfg_error : string
    let cfg = cfg_load(config_path, cfg_error)
    if (!empty(cfg_error)) {
        print("MODEL LIST FAILED: {cfg_error}\n")
        return 2
    }
    print("MODEL LIST provider={cfg.provider} base={cfg.base_url}\n")
    let discovered = models_discover(cfg)
    if (!discovered.ok) {
        print("MODEL LIST FAILED: {discovered.error}\n")
        print("Start Ollama and check the tag with `ollama list`, or fix base_url in {config_path}.\n")
        return 2
    }
    for (tag in discovered.models) {
        let marker = tag == cfg.model ? "  <- configured model" : ""
        print("MODEL TAG {tag}{marker}\n")
    }
    if (models_has(discovered.models, cfg.model)) {
        print("MODEL TAG MATCH {cfg.model}\n")
        return 0
    }
    print("MODEL TAG NOT FOUND {cfg.model}\n")
    print("Set `model` in {config_path} to one exact tag printed above.\n")
    return 1
}
