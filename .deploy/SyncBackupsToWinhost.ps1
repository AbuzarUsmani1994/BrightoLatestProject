<#
.SYNOPSIS
    Finds the most recently created local DB and Images backup .rar files,
    deletes their previous counterpart on the Winhost FTP server, and
    uploads the latest ones in their place - so only one backup of each
    kind exists on Winhost at any time, not a growing history. Meant to run
    on the production server, via a Scheduled Task every 6 hours.

.SETUP (run once, on the server)
    1. Store the Winhost FTP credentials, encrypted (DPAPI, tied to this
       Windows account/machine - only decryptable here). Run this
       INTERACTIVELY on the server itself - never paste real credentials
       into a chat conversation:

        $cred = Get-Credential -Message "Enter your Winhost FTP username and password"
        $cred.UserName | Set-Content "C:\Scripts\ftp_user.txt"
        $cred.Password | ConvertFrom-SecureString | Set-Content "C:\Scripts\ftp_cred.txt"

       (Skip this if you already did it for the other backup scripts - the
       same two files are reused here.)

    2. IMPORTANT - the Winhost FTP account's root IS the public website's
       folder (confirmed: "Path to root" in Winhost's Site Manager matches
       the live domain). Uploading backups straight into FTP root would make
       them downloadable by anyone at https://yourdomain/Brightoo_latest.rar.
       This script instead targets "App_Data" - a reserved ASP.NET folder
       name that IIS/ASP.NET blocks direct web requests to automatically
       (no Web.config needed), so files there can't be downloaded over the
       web regardless of filename. Before the first run, check there's
       actually free disk quota on the Winhost account for these uploads -
       "550 There is not enough space on the disk" means it's currently full.

    3. Save this file on the server at C:\Scripts\SyncBackupsToWinhost.ps1

    4. Register the Scheduled Task (elevated PowerShell, on the server).
       Pass the real Winhost FTP hostname via -FtpHost:

        $action = New-ScheduledTaskAction -Execute "PowerShell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"C:\Scripts\SyncBackupsToWinhost.ps1`" -FtpHost `"ftp.workforcepk.com`""
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration (New-TimeSpan -Days 3650)
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

        Register-ScheduledTask -TaskName "SyncBackupsToWinhost-Every6Hours" `
            -Action $action -Trigger $trigger -Principal $principal `
            -Description "Uploads the latest DB/Images backups to Winhost, replacing the previous ones"

    5. Test once manually before trusting the schedule:
        Start-ScheduledTask -TaskName "SyncBackupsToWinhost-Every6Hours"

.NOTE
    This keeps only ONE backup of each kind on Winhost at a time (the
    latest), not a history - if the latest upload is bad (a corrupt dump,
    or this server being compromised mid-upload), there's no older Winhost
    copy to fall back to. The local D:\DatabaseBackups / D:\ImageBackups
    folders still keep 2 days of history for that reason - Winhost is
    "off-server protection for the current state," not a substitute for
    the local retention window.

    Stagger this task's start time 15-30 minutes AFTER the DB/Images backup
    tasks each run (not at the same time), or it may upload last cycle's
    backup instead of the one just created.

    This is separate from, and supersedes, the basic FTP upload built into
    BackupDatabase.ps1/BackupImagesFolder.ps1 earlier - those stay inert
    unless you explicitly pass -FtpHost to them too, which would duplicate
    uploads with a different (timestamped, accumulating) naming scheme.
    Don't enable both at once.
#>

param(
    [string]$DbBackupFolder = "D:\DatabaseBackups",
    [string]$ImagesBackupFolder = "D:\ImageBackups",
    [string]$FtpHost = "",              # Winhost FTP hostname, e.g. "ftp.workforcepk.com"
    [int]$FtpPort = 21,
    [string]$FtpUserFile = "C:\Scripts\ftp_user.txt",
    [string]$FtpCredFile = "C:\Scripts\ftp_cred.txt",
    [string[]]$DbNames = @("Brightoo", "BrightoUAE"),
    # Reserved ASP.NET folder - IIS blocks direct web requests to anything
    # under here automatically, so it's safe even though FTP root is the
    # live public website's folder. Do NOT change this to a plain folder
    # name without adding its own access-denial Web.config.
    [string]$RemoteDirectory = "App_Data"
)

function Get-FtpCredential {
    $ftpUser = Get-Content $FtpUserFile
    $securePassword = Get-Content $FtpCredFile | ConvertTo-SecureString
    $ftpPassword = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword))
    return New-Object System.Net.NetworkCredential($ftpUser, $ftpPassword)
}

function Remove-RemoteFtpFile {
    param([string]$RemoteFileName, [System.Net.NetworkCredential]$Credential)
    try {
        $ftpUri = "ftp://$FtpHost`:$FtpPort/$RemoteDirectory/$RemoteFileName"
        $request = [System.Net.FtpWebRequest]::Create($ftpUri)
        $request.Method = [System.Net.WebRequestMethods+Ftp]::DeleteFile
        $request.Credentials = $Credential
        $response = $request.GetResponse()
        $response.Close()
        Write-Output "Deleted previous $RemoteFileName on $FtpHost"
    } catch {
        # Not found on first run is expected/fine - anything else still lets
        # the upload attempt proceed and surface its own error if real.
        Write-Output "No previous $RemoteFileName to delete (or delete failed) - continuing."
    }
}

function Send-FileToFtp {
    param([string]$LocalFilePath, [string]$RemoteFileName, [System.Net.NetworkCredential]$Credential)
    try {
        $ftpUri = "ftp://$FtpHost`:$FtpPort/$RemoteDirectory/$RemoteFileName"
        $request = [System.Net.FtpWebRequest]::Create($ftpUri)
        $request.Method = [System.Net.WebRequestMethods+Ftp]::UploadFile
        $request.Credentials = $Credential
        $request.UseBinary = $true
        $request.UsePassive = $true

        $fileContent = [System.IO.File]::ReadAllBytes($LocalFilePath)
        $request.ContentLength = $fileContent.Length

        $requestStream = $request.GetRequestStream()
        $requestStream.Write($fileContent, 0, $fileContent.Length)
        $requestStream.Close()

        $response = $request.GetResponse()
        Write-Output "Uploaded $RemoteFileName to $FtpHost - Status: $($response.StatusDescription)"
        $response.Close()
    } catch {
        Write-Error "Upload of $RemoteFileName failed: $($_.Exception.Message) - check ftp_user.txt/ftp_cred.txt hold the correct Winhost FTP username/password."
    }
}

function Sync-LatestBackup {
    param([string]$LocalFolder, [string]$FilePrefix, [string]$RemoteFileName, [System.Net.NetworkCredential]$Credential)

    $latest = Get-ChildItem -Path $LocalFolder -Filter "$FilePrefix*.rar" |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if (-not $latest) {
        Write-Error "No local backup found matching '$FilePrefix*.rar' in $LocalFolder - skipping."
        return
    }

    Remove-RemoteFtpFile -RemoteFileName $RemoteFileName -Credential $Credential
    Send-FileToFtp -LocalFilePath $latest.FullName -RemoteFileName $RemoteFileName -Credential $Credential
}

if ([string]::IsNullOrEmpty($FtpHost)) {
    Write-Error "FtpHost is not set - pass -FtpHost when registering the Scheduled Task."
    exit 1
}

$credential = Get-FtpCredential

foreach ($db in $DbNames) {
    Sync-LatestBackup -LocalFolder $DbBackupFolder -FilePrefix "$db`_" -RemoteFileName "$db`_latest.rar" -Credential $credential
}

Sync-LatestBackup -LocalFolder $ImagesBackupFolder -FilePrefix "Images_" -RemoteFileName "Images_latest.rar" -Credential $credential
