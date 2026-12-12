$ErrorActionPreference = 'Stop'

$RootDir = Split-Path -Parent $PSScriptRoot
Push-Location $RootDir

try {
    $TargetDir = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $RootDir 'target' }
    $DebugDir = Join-Path $TargetDir 'debug'
    $DllPath = Join-Path $DebugDir 'opendiff_ffi.dll'
    $ImportLibPath = Join-Path $DebugDir 'opendiff_ffi.dll.lib'

    $SwiftPackageDir = Join-Path $RootDir 'ios\OpenDiffKit'
    $SwiftSourcesDir = Join-Path $SwiftPackageDir 'Sources\OpenDiffKit'
    $FfiSourcesDir = Join-Path $SwiftPackageDir 'Sources\OpenDiffFFI'

    New-Item -ItemType Directory -Force -Path $SwiftSourcesDir | Out-Null
    New-Item -ItemType Directory -Force -Path $FfiSourcesDir | Out-Null

    Write-Host 'Building opendiff-ffi (debug)...'
    cargo build -p opendiff-ffi
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    if (-not (Test-Path $DllPath)) {
        throw "Expected opendiff_ffi.dll at $DllPath"
    }
    if (-not (Test-Path $ImportLibPath)) {
        throw "Expected opendiff_ffi.dll.lib at $ImportLibPath"
    }

    $StagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ("opendiff-uniffi-" + [System.Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $StagingDir | Out-Null

    try {
        Write-Host 'Generating UniFFI Swift bindings and C FFI headers...'
        cargo run -p opendiff-ffi --bin uniffi-bindgen -- generate `
            --library $DllPath `
            --language swift `
            --out-dir $StagingDir
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

        Copy-Item (Join-Path $StagingDir 'opendiff_ffi.swift') (Join-Path $SwiftSourcesDir 'opendiff_ffi.swift') -Force
        Copy-Item (Join-Path $StagingDir 'opendiff_ffiFFI.h') (Join-Path $FfiSourcesDir 'opendiff_ffiFFI.h') -Force

        $RawModuleMap = Get-Content (Join-Path $StagingDir 'opendiff_ffiFFI.modulemap') -Raw
        $FilteredLines = ($RawModuleMap -split "`r?`n") | Where-Object {
            $trimmed = $_.Trim()
            -not ($trimmed.StartsWith('use "Darwin"') -or $trimmed.StartsWith('use "_Builtin_'))
        }
        $PortableModuleMap = ($FilteredLines -join "`n").TrimEnd() + "`n"
        [System.IO.File]::WriteAllText(
            (Join-Path $FfiSourcesDir 'module.modulemap'),
            $PortableModuleMap,
            [System.Text.UTF8Encoding]::new($false)
        )
    } finally {
        if (Test-Path $StagingDir) {
            Remove-Item -Path $StagingDir -Recurse -Force
        }
    }

    $env:PATH = "$DebugDir;$env:PATH"

    Write-Host 'Building OpenDiffKit and tests via SwiftPM...'
    swift build --package-path $SwiftPackageDir --build-tests
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $SwiftBinDir = (swift build --package-path $SwiftPackageDir --show-bin-path).Trim()
    if ($LASTEXITCODE -eq 0 -and $SwiftBinDir -and (Test-Path $SwiftBinDir)) {
        Copy-Item $DllPath (Join-Path $SwiftBinDir 'opendiff_ffi.dll') -Force
    }

    Write-Host 'Running OpenDiffKit XCTests on Windows...'
    swift test --package-path $SwiftPackageDir --skip-build
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Pop-Location
}
