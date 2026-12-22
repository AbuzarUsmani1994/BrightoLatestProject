<#
.SYNOPSIS
    Backs up the Brightoo and BrightoUAE databases, compresses each to .rar,
    and prunes backups older than $RetentionDays (default: 2 days). Meant to
    run on the production server itself (T420ZOSA), via a Scheduled Task
    that fires every 6 hours.

.SETUP (run once, on the server)
    1. Grant the backup-running account permission on each database (run in
       SSMS, connected to T420ZOSA\BRIGHTOSALES):

        USE Brightoo;
        GO
        IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'NT AUTHORITY\SYSTEM')
            CREATE LOGIN [NT AUTHORITY\SYSTEM] FROM WINDOWS;
        GO
        IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'NT AUTHORITY\SYSTEM')
            CREATE USER [NT AUTHORITY\SYSTEM] FOR LOGIN [NT AUTHORITY\SYSTEM];
        GO
        ALTER ROLE db_backupoperator ADD MEMBER [NT AUTHORITY\SYSTEM];
        GO

        USE BrightoUAE;
        GO
        IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'NT AUTHORITY\SYSTEM')
            CREATE USER [NT AUTHORITY\SYSTEM] FOR LOGIN [NT AUTHORITY\SYSTEM];
        GO
        ALTER ROLE db_backupoperator ADD MEMBER [NT AUTHORITY\SYSTEM];
        GO

    2. Save this file on the server at C:\Scripts\BackupDatabase.ps1
       (or adjust the path used in step 3 to match wherever you put it).

    3. If you previously registered "BrightoDB-Backup-Twice-Daily", remove it
       first so backups don't run on two overlapping schedules:
        Unregister-ScheduledTask -TaskName "BrightoDB-Backup-Twice-Daily" -Confirm:$false

       Register the new Scheduled Task (elevated PowerShell, on the server).
       -Daily only supports once-per-day, so every-6-hours needs a -Once
       trigger with a repetition interval instead:

        $action = New-ScheduledTaskAction -Execute "PowerShell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"C:\Scripts\BackupDatabase.ps1`""
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration ([TimeSpan]::MaxValue)
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

        Register-ScheduledTask -TaskName "BrightoDB-Backup-Every6Hours" `
            -Action $action -Trigger $trigger -Principal $principal `
            -Description "Backs up Brightoo and BrightoUAE every 6 hours, compressed to RAR"

    4. Test once manually before trusting the schedule:
        Start-ScheduledTask -TaskName "BrightoDB-Backup-Every6Hours"
       then check $BackupFolder below for the .rar files.

.NOTE
    This keeps backups on this same server only. A ransomware incident that
    hits this server again would destroy these backups too - ship a copy of
    $BackupFolder off this machine (network share, another server, cloud
    storage) on the same schedule if you want this to actually protect you
    in that scenario, not just against routine data-loss/corruption.
#>

param(
    [string]$ServerInstance = "T420ZOSA\BRIGHTOSALES",
    [string[]]$Databases = @("Brightoo", "BrightoUAE"),
    [string]$BackupFolder = "D:\DatabaseBackups",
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

foreach ($Database in $Databases) {
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $bakFile = Join-Path $BackupFolder "$Database`_$timestamp.bak"
    $rarFile = Join-Path $BackupFolder "$Database`_$timestamp.rar"

    $backupQuery = "BACKUP DATABASE [$Database] TO DISK = N'$bakFile' WITH FORMAT, INIT, NAME = N'$Database-FullBackup', STATS = 10"
    sqlcmd -S $ServerInstance -E -Q $backupQuery

    if (-not (Test-Path $bakFile)) {
        Write-Error "Backup failed for $Database - $bakFile was never created."
        continue
    }

    & $RarExe a -m5 -ep1 $rarFile $bakFile

    if (Test-Path $rarFile) {
        Remove-Item $bakFile -Force
        Send-FileToFtp -LocalFilePath $rarFile -RemoteFileName (Split-Path $rarFile -Leaf)
    } else {
        Write-Error "RAR compression failed for $Database - keeping the raw .bak file."
        continue
    }
}

Get-ChildItem -Path $BackupFolder -Filter "*.rar" |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$RetentionDays) } |
    Remove-Item -Force
