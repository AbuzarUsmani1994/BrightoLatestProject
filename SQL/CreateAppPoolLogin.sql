-- One-time setup: grant the IIS application pool's Windows identity least-privilege
-- access to the database, so the connection string can use Integrated Security
-- instead of a SQL login + password.
--
-- BEFORE RUNNING:
--   1. Replace 'YourAppPoolName' below with the actual IIS application pool name
--      (check IIS Manager -> Application Pools) running this site.
--   2. Confirm the app pool's Identity is set to ApplicationPoolIdentity
--      (IIS Manager -> Application Pools -> Advanced Settings -> Identity).
--   3. Replace the database name if it is not the one this app actually uses in
--      production (dev App.config files in this repo point at "GPSalesForceApp",
--      not "Brighto" - confirm which name production actually runs against).
--
-- Run as a sysadmin / db_owner, once, against the target server:
--   sqlcmd -S <server> -d <database> -E -i "SQL/CreateAppPoolLogin.sql"

DECLARE @LoginName SYSNAME = N'IIS APPPOOL\YourAppPoolName';

IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = @LoginName)
BEGIN
    DECLARE @sql NVARCHAR(400) = N'CREATE LOGIN [' + @LoginName + N'] FROM WINDOWS;';
    EXEC (@sql);
END
GO

DECLARE @LoginName SYSNAME = N'IIS APPPOOL\YourAppPoolName';

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = @LoginName)
BEGIN
    DECLARE @sql NVARCHAR(400) = N'CREATE USER [' + @LoginName + N'] FOR LOGIN [' + @LoginName + N'];';
    EXEC (@sql);
END
GO

-- Least privilege: read/write data, but NOT db_owner/sysadmin. If the app relies
-- heavily on stored procedures, prefer granting EXECUTE on just those procedures
-- instead of blanket db_datawriter - tighter, but more setup. Start here, tighten later.
DECLARE @LoginName SYSNAME = N'IIS APPPOOL\YourAppPoolName';
DECLARE @sql NVARCHAR(400);

SET @sql = N'ALTER ROLE db_datareader ADD MEMBER [' + @LoginName + N'];';
EXEC (@sql);
SET @sql = N'ALTER ROLE db_datawriter ADD MEMBER [' + @LoginName + N'];';
EXEC (@sql);
GO

-- Verify: should show the login exists, is NOT sysadmin, and has reader/writer only.
DECLARE @LoginName SYSNAME = N'IIS APPPOOL\YourAppPoolName';
SELECT
    dp.name AS DatabaseUser,
    r.name  AS RoleName
FROM sys.database_role_members drm
JOIN sys.database_principals dp ON drm.member_principal_id = dp.principal_id
JOIN sys.database_principals r  ON drm.role_principal_id   = r.principal_id
WHERE dp.name = @LoginName;
GO
