-- Diagnostic only, not a migration. Run with the app's actual connection:
-- sqlcmd -S <server> -d <database> -E -i "SQL/CheckConnectionPermissions.sql"
-- (swap -E for -U/-P if the real prod connection string uses SQL auth instead of
-- Windows auth - check the real Web.config on the server for that.)

SELECT
    SUSER_SNAME()                          AS LoginName,
    CURRENT_USER                           AS DatabaseUser,
    IS_SRVROLEMEMBER('sysadmin')           AS Is_SysAdmin,       -- 1 = full control of the whole SQL Server instance
    IS_SRVROLEMEMBER('serveradmin')        AS Is_ServerAdmin,
    IS_SRVROLEMEMBER('securityadmin')      AS Is_SecurityAdmin,
    IS_ROLEMEMBER('db_owner')              AS Is_DbOwner,        -- 1 = full control of this one database
    IS_ROLEMEMBER('db_ddladmin')           AS Is_DdlAdmin,
    IS_ROLEMEMBER('db_datareader')         AS Is_DataReader,
    IS_ROLEMEMBER('db_datawriter')         AS Is_DataWriter;
GO

-- Can this login run arbitrary OS commands from SQL Server? Should be 0.
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
EXEC sp_configure 'xp_cmdshell';
GO

-- Every server-level role this login belongs to.
SELECT sp.name AS ServerRole
FROM sys.server_role_members srm
JOIN sys.server_principals sp ON srm.role_principal_id = sp.principal_id
JOIN sys.server_principals me ON srm.member_principal_id = me.principal_id
WHERE me.name = SUSER_SNAME();
GO
