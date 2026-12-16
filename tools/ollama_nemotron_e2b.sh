#!/bin/sh
# Import the official Nemotron 3.5 Bolt E2B Q4_K_M GGUF into local Ollama.
#
# This is a convenience for the AI chat only; it is NOT part of the CMake
# build and does not need root.  The resulting local tag is:
#
#     nemotron-3.5-bolt:e2b
#
# Override ONETRI_OLLAMA_MODEL_DIR to keep the ~4 GB download elsewhere.
set -eu

MODEL_TAG="nemotron-3.5-bolt:e2b"
MODEL_NAME="Nemotron-3.5-Bolt-E2B-Q4_K_M.gguf"
MODEL_URL="https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Bolt-E2B-2GB/resolve/main/${MODEL_NAME}"
MODEL_DIR="${ONETRI_OLLAMA_MODEL_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/onetri/models}"

if ! command -v ollama >/dev/null 2>&1; then
    echo "ollama is not installed: https://ollama.com/download" >&2
    exit 2
fi
if ! ollama list >/dev/null 2>&1; then
    echo "Ollama is not running. Start it first (for example: sudo systemctl enable --now ollama)." >&2
    exit 2
fi
if ollama list | awk 'NR > 1 {print $1}' | grep -Fqx "$MODEL_TAG"; then
    echo "Ollama model already present: $MODEL_TAG"
    ollama list
    exit 0
fi

mkdir -p "$MODEL_DIR"
cd "$MODEL_DIR"
if [ ! -s "$MODEL_NAME" ]; then
    echo "Downloading $MODEL_URL"
    curl -fL --retry 3 -C - -o "$MODEL_NAME" "$MODEL_URL"
fi
cat > Modelfile.e2b <<'EOF'
FROM ./Nemotron-3.5-Bolt-E2B-Q4_K_M.gguf
PARAMETER temperature 1.0
PARAMETER top_p 0.95
PARAMETER num_ctx 8192
EOF
ollama create "$MODEL_TAG" -f Modelfile.e2b
ollama list
