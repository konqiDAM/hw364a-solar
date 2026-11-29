$root = $PSScriptRoot
$env:ARDUINO_DIRECTORIES_DATA = Join-Path $root '.arduino\data'
$env:ARDUINO_DIRECTORIES_DOWNLOADS = Join-Path $root '.arduino\downloads'
$env:ARDUINO_DIRECTORIES_USER = Join-Path $root '.arduino\user'
$env:ARDUINO_DIRECTORIES_BUILDS = Join-Path $root '.arduino\builds'

# $args, not a param block: an advanced-function param binding swallows short flags like "-p COM3".
& (Join-Path $root 'tools\arduino-cli.exe') --config-file (Join-Path $root '.arduino\arduino-cli.yaml') @args
exit $LASTEXITCODE
