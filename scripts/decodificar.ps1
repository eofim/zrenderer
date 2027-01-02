# Abre um .gsf, .gpf, .grf ou .rgz com a GRF.dll do RoPatchDownloader, a unica que le a cifra GPakEx, e grava o conteudo
# aberto em um arquivo simples: tamanho do nome, nome em CP949, tamanho e dados. Quem chama e le e o scripts/patches.py.
param([string] $Lib, [string] $Archive, [string] $Output, [switch] $OnlyEncrypted, [string] $OnlyOld, [string] $OnlyNames)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
try {
    $env:PATH = "$Lib;$env:PATH" # Para a zstd.dll, que nao e .NET
    # As DLLs pedem versoes um pouco diferentes umas das outras: vale a que esta na pasta. Em C#, porque a GRF.dll
    # tambem as pede de outras threads, onde um bloco do PowerShell nao roda
    Add-Type @'
using System; using System.IO; using System.Reflection;
public static class Libraries {
    public static void Use(string folder) {
        AppDomain.CurrentDomain.AssemblyResolve += (sender, wanted) => {
            string path = Path.Combine(folder, new AssemblyName(wanted.Name).Name + ".dll");
            return File.Exists(path) ? Assembly.LoadFrom(path) : null;
        };
    }
}
'@
    [Libraries]::Use($Lib)
    'GRF', 'Utilities' | ForEach-Object { [void][Reflection.Assembly]::LoadFrom("$Lib\$_.dll") }
    [GRF.GrfSystem.Settings]::TempPath = "$Output.tmp"
    # Os nomes passam por 1252 na ida e na volta para os bytes sairem como estavam
    # Por reflexao: o PowerShell recusa essa classe, que tem campos com o mesmo nome em maiusculas e minusculas
    [void][Utilities.Services.EncodingService].GetMethod('SetDisplayEncoding', [type[]] @([int])).Invoke($null, @(1252))
    $ansi = [Text.Encoding]::GetEncoding(1252)
    $root = [GRF.FileFormats.RgzFormat.Rgz]::Root

    $grf = New-Object GRF.Core.GrfHolder $Archive
    if (!$grf.IsOpened) { throw 'nao consegui abrir' }
    $writer = New-Object IO.BinaryWriter ([IO.File]::Create($Output))
    try {
        foreach ($entry in $grf.FileTable.Entries) {
            if ($OnlyEncrypted -and !$entry.GravityEncrypted) { continue }
            # Com a cifra antiga, a DES, e o nome pedido
            if ($OnlyOld -and (!([int] $entry.Flags -band 6) -or $entry.RelativePath -notmatch $OnlyOld)) { continue }
            if ($OnlyNames -and $entry.RelativePath -notmatch $OnlyNames) { continue }
            if ($entry.Flags -band [GRF.Core.EntryType]::RemoveFile) { continue }
            $path = $entry.RelativePath
            # A Gravity as vezes guarda pastas como se fossem arquivos
            if ([IO.Path]::GetExtension($path) -eq '' -and $grf.FileTable.ContainsDirectory($path)) { continue }
            if ($path.StartsWith($root, 'OrdinalIgnoreCase')) { $path = $path.Substring($root.Length) }
            $name = $ansi.GetBytes($path.TrimStart('\', '/'))
            $data = $entry.GetDecompressedData()
            $writer.Write([int] $name.Length); $writer.Write($name)
            $writer.Write([int] $data.Length); $writer.Write($data)
        }
    }
    finally { $writer.Close(); $grf.Close() }
}
catch {
    [Console]::Error.WriteLine("$Archive`: $($_.Exception.Message)")
    exit 1
}
finally { if (Test-Path "$Output.tmp") { Remove-Item "$Output.tmp" -Recurse -Force } }
