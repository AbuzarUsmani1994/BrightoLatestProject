<#
.SYNOPSIS
    Compresses the entire Images folder into a timestamped .rar, and prunes
    archives older than $RetentionDays (default: 2 days). Meant to run on
    the production server itself, via a Scheduled Task that fires every 6
    hours.

.SETUP (run once, on the server)
    1. Save this file on the server at C:\Scripts\BackupImagesFolder.ps1
       (or adjust the path used in step 2 to match wherever you put it).

    2. Register the Scheduled Task (elevated PowerShell, on the server).
       -Daily only supports once-per-day, so every-6-hours needs a -Once
       trigger with a repetition interval instead. Use a large-but-valid
       RepetitionDuration (10 years here) - [TimeSpan]::MaxValue overflows
       Task Scheduler's XML duration format and fails to register:

        $action = New-ScheduledTaskAction -Execute "PowerShell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"C:\Scripts\BackupImagesFolder.ps1`""
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration (New-TimeSpan -Days 3650)
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

        Register-ScheduledTask -TaskName "BrightoImages-Backup-Every6Hours" `
            -Action $action -Trigger $trigger -Principal $principal `
            -Description "Compresses the Images folder to RAR every 6 hours"

    3. Test once manually before trusting the schedule:
        Start-ScheduledTask -TaskName "BrightoImages-Backup-Every6Hours"
       then check $BackupFolder below for the .rar file.

.NOTE
    Same caveat as the database backup: this stays on this same server, so
    it doesn't protect against this server being hit again - ship a copy of
    $BackupFolder off this machine on the same schedule if you want real
    protection against that scenario, not just routine data loss.

    JPEGs are already compressed, so -m1 (fastest) is used instead of max
    compression - -m5 would take much longer for almost no size benefit here.
#>

param(
    [string]$ImagesFolder = "E:\Brighto\BrightoNewPublish\Images",
    [string]$BackupFolder = "D:\ImageBackups",
    [string]$RarExe = "C:\Program Files\WinRAR\Rar.exe",
    [int]$RetentionDays = 2,
    [string]$FtpHost = "",            # e.g. "ftp.yourdomain.com" - leave blank to skip the off-server upload
    [int]$FtpPort = 21,
    [string]$FtpUserFile = "C:\Scripts\ftp_user.txt",
    [string]$FtpCredFile = "C:\Scripts\ftp_cred.txt"
)

function Send-FileToFtp {
    param([string]$LocalFilePath, [string]$RemoteFileName)
    if ([string]::IsNullOrEmpty($FtpHost)) { return }

    $ftpUser = Get-Content $FtpUserFile
    $securePassword = Get-Content $FtpCredFile | ConvertTo-SecureString
    $ftpPassword = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword))

    $ftpUri = "ftp://$FtpHost`:$FtpPort/$RemoteFileName"
    $ftpRequest = [System.Net.FtpWebRequest]::Create($ftpUri)
    $ftpRequest.Method = [System.Net.WebRequestMethods+Ftp]::UploadFile
    $ftpRequest.Credentials = New-Object System.Net.NetworkCredential($ftpUser, $ftpPassword)
    $ftpRequest.UseBinary = $true
    $ftpRequest.UsePassive = $true

    $fileContent = [System.IO.File]::ReadAllBytes($LocalFilePath)
    $ftpRequest.ContentLength = $fileContent.Length

    $requestStream = $ftpRequest.GetRequestStream()
    $requestStream.Write($fileContent, 0, $fileContent.Length)
    $requestStream.Close()

    $response = $ftpRequest.GetResponse()
    Write-Output "Uploaded $RemoteFileName to $FtpHost - Status: $($response.StatusDescription)"
    $response.Close()
}

if (-not (Test-Path $BackupFolder)) {
    New-Item -ItemType Directory -Path $BackupFolder -Force | Out-Null
}

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$rarFile = Join-Path $BackupFolder "Images_$timestamp.rar"

& $RarExe a -r -m1 -ep1 $rarFile $ImagesFolder

if (-not (Test-Path $rarFile)) {
    Write-Error "RAR compression of Images folder failed - $rarFile was never created."
    exit 1
}

Send-FileToFtp -LocalFilePath $rarFile -RemoteFileName (Split-Path $rarFile -Leaf)

Get-ChildItem -Path $BackupFolder -Filter "*.rar" |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$RetentionDays) } |
    Remove-Item -Force
