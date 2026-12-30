alter session set nls_date_format = 'DD-MM-YYYY';

/*
set markup csv on delimiter , quote on
set feedback off
set verify off
set echo off

spool G:\OracleExportFolder\data_jazdy_instancie_zaklad.csv
select * from data_jazdy_instancie_zaklad;
spool off

spool G:\OracleExportFolder\data_jazdy_segmenty_obsadenosti.csv
select * from data_jazdy_segmenty_obsadenosti;
spool off

-- powershell merge skript:
$folder = "G:\OracleExportFolder\TrenovacieData"
$outputFile = Join-Path $folder "ml_jazdy_trening_zaklad_v1.csv"

$files = @(
    (Join-Path $folder "ml_jazdy_trening_zaklad_v1_2020.csv"),
    (Join-Path $folder "ml_jazdy_trening_zaklad_v1_2023.csv"),
    (Join-Path $folder "ml_jazdy_trening_zaklad_v1_2024.csv"),
    (Join-Path $folder "ml_jazdy_trening_zaklad_v1_2025.csv")
)

if (Test-Path $outputFile) {
    Remove-Item $outputFile
}

# First file with header
Get-Content $files[0] | Set-Content $outputFile

# Remaining files without header
for ($i = 1; $i -lt $files.Count; $i++) {
    Get-Content $files[$i] | Select-Object -Skip 1 | Add-Content $outputFile
}

Write-Host "Combined file created: $outputFile"
*/

select count(*) from data_jazdy_instancie_zaklad;
select count(*) from data_jazdy_segmenty_obsadenosti;
