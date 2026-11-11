param(
    [Parameter(Mandatory = $true)][string]$AiWorkspace,
    [string]$Cmake,
    [string]$Ninja,
    [string]$Ndk
)
$ErrorActionPreference = 'Stop'
$appRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$aiRoot = (Resolve-Path -LiteralPath $AiWorkspace).Path
function App-Path([string]$relative) {
    $target = [IO.Path]::GetFullPath((Join-Path $appRoot $relative))
    if (-not $target.StartsWith($appRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Output escapes the application directory'
    }
    return $target
}
function Verify-File([string]$path, [long]$bytes, [string]$sha) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing input: $path" }
    if ((Get-Item -LiteralPath $path).Length -ne $bytes -or
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $sha) {
        throw "Input integrity mismatch: $path"
    }
}
function Copy-App([string]$source, [string]$relative) {
    $target = App-Path $relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath $source -Destination $target -Force
}
$manifest = Get-Content -LiteralPath (App-Path 'assets/ai/model_manifest.json') -Raw | ConvertFrom-Json
if ($manifest.model_id -ne 'carcare-rpm-q4-v1' -or
    $manifest.sha256 -ne 'b000353794020935c052d3df7bd823e7a2d0f9fe2e1676fca0a54be6fb2cc1f6' -or
    $manifest.bytes -ne 397807520) { throw 'Unexpected model manifest' }
$model = Join-Path $aiRoot 'carcare_ml/artifacts/carcare-0.5b-q4_k_m.gguf'
Verify-File $model $manifest.bytes $manifest.sha256
$runtimeRoot = Join-Path $aiRoot 'carcare_ml/artifacts/runtime-android'
$lockPath = Join-Path $aiRoot 'carcare_ml/artifacts/llama-runtime-lock.json'
$lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
if ($lock.llama_cpp_commit -ne $manifest.llama_cpp_commit -or $lock.android.abi -ne 'arm64-v8a') {
    throw 'Runtime revision or ABI mismatch'
}
$runtimeFiles = @($lock.android.files.PSObject.Properties | Where-Object {
    $_.Name -match '^(include/|lib/|LICENSE|NOTICE)'
})
foreach ($entry in $runtimeFiles) {
    if ($entry.Name -match '\.\.' -or [IO.Path]::IsPathRooted($entry.Name)) { throw 'Unsafe runtime entry' }
    Verify-File (Join-Path $runtimeRoot $entry.Name) $entry.Value.bytes $entry.Value.sha256
}
if (-not $Cmake) { $Cmake = Join-Path $aiRoot '.venv-gguf-convert/Scripts/cmake.exe' }
if (-not $Ninja) { $Ninja = Join-Path $aiRoot '.venv-gguf-convert/Scripts/ninja.exe' }
if (-not $Ndk) { $Ndk = Join-Path $aiRoot 'carcare_ml/.setup/android-ndk-r30' }
$ndkProperties = Get-Content -LiteralPath (Join-Path $Ndk 'source.properties') -Raw
if ($ndkProperties -notmatch 'Pkg.Revision\s*=\s*30\.0\.16248370') { throw 'Expected pinned NDK r30, 30.0.16248370' }
foreach ($executable in @($Cmake, $Ninja)) {
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw "Missing build tool: $executable" }
}
# No app files are changed until model, runtime and toolchain inputs pass checks.
Copy-App $model 'assets/ai/carcare-rpm-q4_k_m.gguf'
foreach ($entry in $runtimeFiles) {
    $relative = $entry.Name
    if ($relative.StartsWith('include/')) { $destination = 'android/app/src/main/cpp/' + $relative }
    elseif ($relative.StartsWith('lib/')) { $destination = 'android/app/src/main/jniLibs/arm64-v8a/' + $relative.Substring(4) }
    else { $destination = 'assets/ai/licenses/' + $relative }
    Copy-App (Join-Path $runtimeRoot $relative) $destination
}
$thirdParty = Join-Path $aiRoot 'carcare_ml/integration/carcare-rpm-integration/licenses/third-party'
$notices = [Text.StringBuilder]::new()
foreach ($file in (Get-ChildItem -LiteralPath $thirdParty -Recurse -File | Sort-Object FullName)) {
    [void]$notices.AppendLine(('===== ' + $file.FullName.Substring($thirdParty.Length + 1).Replace('\', '/') + ' ====='))
    [void]$notices.AppendLine([IO.File]::ReadAllText($file.FullName))
    [void]$notices.AppendLine()
}
[IO.File]::WriteAllText((App-Path 'assets/ai/licenses/THIRD_PARTY_NOTICES.txt'), $notices.ToString(), [Text.UTF8Encoding]::new($false))
$source = App-Path 'android/app/src/main/cpp'
$build = App-Path 'build/qwen-native'
$toolchain = Join-Path $Ndk 'build/cmake/android.toolchain.cmake'
& $Cmake -S $source -B $build -G Ninja "-DCMAKE_MAKE_PROGRAM=$Ninja" "-DCMAKE_TOOLCHAIN_FILE=$toolchain" -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 -DANDROID_STL=c++_shared -DCMAKE_BUILD_TYPE=Release
if ($LASTEXITCODE -ne 0) { throw 'JNI CMake configuration failed' }
& $Cmake --build $build --target carcare_qwen
if ($LASTEXITCODE -ne 0) { throw 'JNI compilation failed' }
Copy-App (Join-Path $build 'libcarcare_qwen.so') 'android/app/src/main/jniLibs/arm64-v8a/libcarcare_qwen.so'
Verify-File (App-Path 'assets/ai/carcare-rpm-q4_k_m.gguf') $manifest.bytes $manifest.sha256
Write-Output 'Pinned Qwen assets and Android arm64 runtime prepared.'
