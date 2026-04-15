param([switch]$Offline)
$ErrorActionPreference = "Stop"
# Pull latest image (this is what "up to date" means in Docker-land)
Write-Host "Pulling latest Open WebUI image..."
docker pull ghcr.io/open-webui/open-webui:main
# Recreate container
docker rm -f open-webui 2>$null | Out-Null
# IMPORTANT: pass env vars as separate args (NOT one big string)
$envArgs = @(
  "-e", "OLLAMA_BASE_URL=http://host.docker.internal:11434"
)
if ($Offline) {
  $envArgs += @("-e","OFFLINE_MODE=true")
  $envArgs += @("-e","HF_HUB_OFFLINE=1")
  $envArgs += @("-e","ENABLE_VERSION_UPDATE_CHECK=false")
}
Write-Host "Starting Open WebUI container..."
docker run -d -p 3000:8080 `
  @envArgs `
  -v open-webui:/app/backend/data `
  --name open-webui `
  ghcr.io/open-webui/open-webui:main
Write-Host "Open WebUI: http://localhost:3000"
Start-Process "http://localhost:3000"
Write-Host ""
Write-Host "Container status:"
docker ps --filter "name=open-webui"
