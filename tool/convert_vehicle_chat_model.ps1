param(
    [Parameter(Mandatory = $true)][string]$AiWorkspace,
    [Parameter(Mandatory = $true)][string]$SourceModel
)
$ErrorActionPreference = 'Stop'
$appRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$aiRoot = (Resolve-Path -LiteralPath $AiWorkspace).Path
$sourceRoot = (Resolve-Path -LiteralPath $SourceModel).Path
$manifest = Get-Content -LiteralPath (Join-Path $appRoot 'assets/ai/model_manifest.json') -Raw | ConvertFrom-Json
$export = Get-Content -LiteralPath (Join-Path $sourceRoot 'export_metadata.json') -Raw | ConvertFrom-Json
if ($export.output_contract -ne 'vehicle-chat-v1' -or $manifest.output_contract -ne $export.output_contract -or
    $export.files.'model.safetensors' -ne $manifest.source_model_sha256) {
    throw 'This source is not the pinned vehicle-chat export'
}
foreach ($entry in $export.files.PSObject.Properties) {
    if ([IO.Path]::GetFileName($entry.Name) -ne $entry.Name) { throw 'Unsafe export filename' }
    $actual = (Get-FileHash -LiteralPath (Join-Path $sourceRoot $entry.Name) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $entry.Value) { throw "Export hash mismatch: $($entry.Name)" }
}
$python = Join-Path $aiRoot '.venv-gguf-convert/Scripts/python.exe'
$converter = Join-Path $aiRoot 'carcare_ml/vendor/llama.cpp/convert_hf_to_gguf.py'
$quantizer = Join-Path $aiRoot 'carcare_ml/.build/desktop/bin/llama-quantize.exe'
$output = Join-Path $appRoot 'build/model-update'
[void][IO.Directory]::CreateDirectory($output)
$f16 = Join-Path $output 'vehicle-chat-f16.gguf'
$q4 = Join-Path $output 'carcare-vehicle-chat-q4_k_m.gguf'
& $python $converter $sourceRoot --outfile $f16 --outtype f16
if ($LASTEXITCODE -ne 0) { throw 'GGUF conversion failed' }
& $quantizer $f16 $q4 Q4_K_M 4
if ($LASTEXITCODE -ne 0) { throw 'Q4_K_M quantization failed' }
if ((Get-Item -LiteralPath $q4).Length -ne $manifest.bytes -or
    (Get-FileHash -LiteralPath $q4 -Algorithm SHA256).Hash.ToLowerInvariant() -ne $manifest.sha256) {
    throw 'Converted model does not match the reviewed manifest; no app assets were replaced'
}
Copy-Item -LiteralPath $q4 -Destination (Join-Path $appRoot $manifest.model_asset) -Force
foreach ($name in @('system_prompt.txt', 'reference_catalog.json', 'model_output.schema.json', 'export_metadata.json', 'chat_template.jinja')) {
    Copy-Item -LiteralPath (Join-Path $sourceRoot $name) -Destination (Join-Path $appRoot "assets/ai/$name") -Force
}
Write-Output 'Verified vehicle-chat model and matching contract assets installed. Run prepare_qwen_android.ps1 next.'
