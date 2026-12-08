-- Adds the "Deleted" Business Status option to the dropdown shown on the
-- mobile app's "Edit Business Segment" screen (dbo.BusinessStatus, currently
-- Active / Completed / InActive / Lost). Idempotent - safe to re-run, does
-- nothing if "Deleted" already exists.
IF NOT EXISTS (SELECT 1 FROM dbo.BusinessStatus WHERE Name = 'Deleted')
BEGIN
    INSERT INTO dbo.BusinessStatus (Name, IsActive)
    VALUES ('Deleted', 1);
END
GO
