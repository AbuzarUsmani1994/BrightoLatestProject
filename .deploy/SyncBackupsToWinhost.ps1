<#
.SYNOPSIS
    Finds the most recently created local DB and Images backup .rar files,
    deletes their previous counterpart on the Winhost FTP server, and
    uploads the latest ones in their place - so only one backup of each
    kind exists on Winhost at any time, not a growing history. Meant to run
    on the production server, via a Scheduled Task every 6 hours.

.SETUP (run once, on the server)
    1. Store the Winhost FTP credentials, encrypted with an explicit key
       file (not plain DPAPI - that only decrypts for the SAME Windows
       account that encrypted it, which breaks under a SYSTEM-run Scheduled
       Task). Run this INTERACTIVELY on the server itself - never paste
       real credentials into a chat conversation:

        $key = New-Object byte[] 32
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($key)
        [IO.File]::WriteAllBytes("C:\Scripts\ftp_key.bin", $key)

        $cred = Get-Credential -Message "Enter your Winhost FTP username and password"
        $cred.UserName | Set-Content "C:\Scripts\ftp_user.txt"
        $cred.Password | ConvertFrom-SecureString -Key $key | Set-Content "C:\Scripts\ftp_cred.txt"

       If you set this up before with the old (DPAPI-only) method, redo it
       with the above - the old ftp_cred.txt is not readable with a -Key and
       needs to be regenerated this way.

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
    [string]$FtpKeyFile = "C:\Scripts\ftp_key.bin",
    [string[]]$DbNames = @("Brightoo", "BrightoUAE"),
    # Reserved ASP.NET folder - IIS blocks direct web requests to anything
    # under here automatically, so it's safe even though FTP root is the
    # live public website's folder. Do NOT change this to a plain folder
    # name without adding its own access-denial Web.config.
    [string]$RemoteDirectory = "App_Data",
    [string]$LogFile = "C:\Scripts\SyncBackupsToWinhost.log"
)

# Task Scheduler's History only shows its own internal events (started/
# completed) - it never captures this script's own Write-Output/Write-Error
# text, which otherwise just vanishes on a non-interactive run. Logging
# everything to a file is the only way to see what actually happened on a
# scheduled (SYSTEM) run versus a manual one.
Start-Transcript -Path $LogFile -Append | Out-Null

# Uses an explicit key file (ftp_key.bin) rather than relying on the default
# per-Windows-account DPAPI protection - ConvertTo-SecureString/ConvertFrom-
# SecureString with no -Key only decrypts correctly for the SAME Windows
# account that encrypted it. The Scheduled Task runs as SYSTEM, not whatever
# interactive account ran the one-time setup, so the default DPAPI scoping
# silently fails there even though it works fine when run manually.
function Get-FtpCredential {
    $key = [IO.File]::ReadAllBytes($FtpKeyFile)
    $ftpUser = Get-Content $FtpUserFile
    $securePassword = Get-Content $FtpCredFile | ConvertTo-SecureString -Key $key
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
        # Previously swallowed the real error entirely - showing it now,
        # since "not found" (expected/fine on the first run) and an actual
        # access/lock problem on this exact file look identical otherwise.
        Write-Output "Delete of $RemoteFileName did not succeed - $($_.Exception.Message) - continuing to upload attempt anyway."
    }
}

function Get-RemoteFtpListing {
    param([System.Net.NetworkCredential]$Credential)
    try {
        $ftpUri = "ftp://$FtpHost`:$FtpPort/$RemoteDirectory/"
        $request = [System.Net.FtpWebRequest]::Create($ftpUri)
        $request.Method = [System.Net.WebRequestMethods+Ftp]::ListDirectoryDetails
        $request.Credentials = $Credential
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        Write-Output "Current $RemoteDirectory listing on $FtpHost :"
        Write-Output $reader.ReadToEnd()
        $reader.Close()
        $response.Close()
    } catch {
        Write-Output "Could not list $RemoteDirectory - $($_.Exception.Message)"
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
        return $true
    } catch {
        Write-Error "Upload of $RemoteFileName failed: $($_.Exception.Message) - check ftp_user.txt/ftp_cred.txt hold the correct Winhost FTP username/password."
        return $false
    }
}

# Returns $true/$false so the caller can track overall success and exit with
# a non-zero code on failure - otherwise Task Scheduler reports "completed"
# even when every upload silently failed, since Write-Error alone doesn't
# fail the script.
function Sync-LatestBackup {
    param([string]$LocalFolder, [string]$FilePrefix, [string]$RemoteFileName, [System.Net.NetworkCredential]$Credential)

    $latest = Get-ChildItem -Path $LocalFolder -Filter "$FilePrefix*.rar" |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if (-not $latest) {
        Write-Error "No local backup found matching '$FilePrefix*.rar' in $LocalFolder - skipping."
        return $false
    }

    Remove-RemoteFtpFile -RemoteFileName $RemoteFileName -Credential $Credential
    return Send-FileToFtp -LocalFilePath $latest.FullName -RemoteFileName $RemoteFileName -Credential $Credential
}

$scriptExitCode = 0
try {
    if ([string]::IsNullOrEmpty($FtpHost)) {
        Write-Error "FtpHost is not set - pass -FtpHost when registering the Scheduled Task."
        $scriptExitCode = 1
    } else {
        $credential = Get-FtpCredential
        $allSucceeded = $true

        Get-RemoteFtpListing -Credential $credential

        # Images processed FIRST now, not last - it was consistently the last
        # file in the run that failed (regardless of which one that was),
        # which points to something being exhausted partway through a run
        # (bandwidth/request cap) rather than a problem specific to Images
        # itself. If the failure now shifts to whichever DB file ends up
        # last, that confirms it; if Images itself keeps failing even first,
        # it isn't a "last in line" issue after all.
        if (-not (Sync-LatestBackup -LocalFolder $ImagesBackupFolder -FilePrefix "Images_" -RemoteFileName "Images_latest.rar" -Credential $credential)) {
            $allSucceeded = $false
        }

        # Short pause between uploads in case this is rate-limiting/
        # throttling on Winhost's side rather than a hard quota.
        Start-Sleep -Seconds 5

        foreach ($db in $DbNames) {
            if (-not (Sync-LatestBackup -LocalFolder $DbBackupFolder -FilePrefix "$db`_" -RemoteFileName "$db`_latest.rar" -Credential $credential)) {
                $allSucceeded = $false
            }
            Start-Sleep -Seconds 5
        }

        if (-not $allSucceeded) {
            # Non-zero exit so Task Scheduler's "Last Run Result" actually
            # reflects a real failure instead of showing success every time.
            $scriptExitCode = 1
        }
    }
} catch {
    # Catches anything that would otherwise be an unhandled terminating
    # error (e.g. Get-FtpCredential failing to read/decrypt the key or
    # credential files) - without this, Stop-Transcript below would never
    # run and the log would be silently missing the actual failure.
    Write-Error "Unhandled error: $($_.Exception.Message)"
    $scriptExitCode = 1
} finally {
    Stop-Transcript | Out-Null
}

exit $scriptExitCode
