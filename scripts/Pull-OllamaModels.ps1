param(
  [switch]$WithVision7B
)
$ErrorActionPreference = "Stop"
Write-Host "Pulling base models..."
ollama pull qwen2.5:7b-instruct
ollama pull qwen2.5-coder:7b
ollama pull nomic-embed-text
ollama pull qwen2.5vl:3b
if ($WithVision7B) {
  ollama pull qwen2.5vl:7b
}
Write-Host "DONE pulling models."
