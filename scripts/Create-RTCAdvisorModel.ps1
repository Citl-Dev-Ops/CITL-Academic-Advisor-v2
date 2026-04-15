param(
  [string]$Name = "rtc-advisor",
  [string]$ModelfilePath = ".\ollama\Modelfile.rtc-advisor"
)
$ErrorActionPreference = "Stop"
if (!(Test-Path $ModelfilePath)) { throw "Missing Modelfile: $ModelfilePath" }
Write-Host "Creating Ollama model: $Name"
ollama create $Name -f $ModelfilePath
Write-Host "DONE. Test with: ollama run $Name"
