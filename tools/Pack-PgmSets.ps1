param(
    [string]$MraDirectory = "$PSScriptRoot/mra",
    [Parameter(Mandatory=$true)][string]$ArchiveDirectory,
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$root=(Get-Item -LiteralPath $MraDirectory).FullName
function Read-Part($node) {
    $part=[ordered]@{kind=$node.LocalName}
    foreach($attribute in $node.Attributes){$part[$attribute.Name]=$attribute.Value}
    if($node.LocalName -eq 'interleave') {
        $part.parts=@($node.SelectNodes('part')|ForEach-Object {Read-Part $_})
    } else {$part.text=$node.InnerText}
    return $part
}
$rows=foreach($mra in Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.mra') {
    $xml=([xml](Get-Content -LiteralPath $mra.FullName -Raw)).DocumentElement
    $rom=$xml.SelectSingleNode('rom[@index="0"]')
    if(!$rom){throw "ROM 0 missing in $($mra.FullName)"}
    [ordered]@{set=$xml.setname;title=$xml.name;manifest=$mra.FullName.Substring($root.Length+1);archives=$rom.GetAttribute('zip').Split('|');parts=@($rom.SelectNodes('*')|ForEach-Object {Read-Part $_})}
}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$index=Join-Path $OutputDirectory ([Guid]::NewGuid().ToString()+'.json')
try {
    [IO.File]::WriteAllText($index,(ConvertTo-Json -InputObject @($rows) -Depth 8),[Text.UTF8Encoding]::new($false))
    & node (Join-Path $PSScriptRoot 'pack-pgm.mjs') $index (Get-Item -LiteralPath $ArchiveDirectory).FullName (Get-Item -LiteralPath $OutputDirectory).FullName
    if($LASTEXITCODE){throw "PGM packing failed with code $LASTEXITCODE"}
} finally {
    if([IO.File]::Exists($index)){[IO.File]::Delete($index)}
}
