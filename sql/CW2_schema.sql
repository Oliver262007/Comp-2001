/* =====================================================================
   COMP2001 CW2 - ProfileService database (schema CW2)
   Refined from the CW1 (schema CW1) design.

   Changes from CW1:
   - PasswordHash added (the CW1 ERD had it, the CW1 SQL did not).
   - Email is unique (filtered unique index, so many NULLs are allowed).
   - UpdatedAt added and maintained by sp_UpdateUser.
   - UserLog now records INSERT, UPDATE and DELETE, and stores minimal data
     (no email, names or location) so the audit trail can be kept without
     keeping personal data after a profile is deleted.
   - UserLog is not dropped on re-run, so the audit trail is preserved.
   - Activities -> UserActivities no longer cascades: deleting an activity
     that members still use is blocked instead of silently removing rows.
   - Role changes are a separate procedure (sp_SetUserRole), so a normal
     update or registration can never change a role.
   - Optional least-privilege database role for the API at the end.

   Re-runnable. Requires SQL Server 2016+.
   ===================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'CW2')
    EXEC('CREATE SCHEMA CW2');
GO

/* ---------- Drop in dependency order (UserLog is kept on purpose) ---------- */
IF OBJECT_ID('CW2.trg_Users_AfterInsert','TR') IS NOT NULL DROP TRIGGER CW2.trg_Users_AfterInsert;
IF OBJECT_ID('CW2.trg_Users_AfterUpdate','TR') IS NOT NULL DROP TRIGGER CW2.trg_Users_AfterUpdate;
IF OBJECT_ID('CW2.trg_Users_AfterDelete','TR') IS NOT NULL DROP TRIGGER CW2.trg_Users_AfterDelete;
IF OBJECT_ID('CW2.vw_UserProfile','V')         IS NOT NULL DROP VIEW CW2.vw_UserProfile;
IF OBJECT_ID('CW2.sp_CreateUser','P')          IS NOT NULL DROP PROCEDURE CW2.sp_CreateUser;
IF OBJECT_ID('CW2.sp_GetUser','P')             IS NOT NULL DROP PROCEDURE CW2.sp_GetUser;
IF OBJECT_ID('CW2.sp_GetLoginDetails','P')     IS NOT NULL DROP PROCEDURE CW2.sp_GetLoginDetails;
IF OBJECT_ID('CW2.sp_UpdateUser','P')          IS NOT NULL DROP PROCEDURE CW2.sp_UpdateUser;
IF OBJECT_ID('CW2.sp_SetUserRole','P')         IS NOT NULL DROP PROCEDURE CW2.sp_SetUserRole;
IF OBJECT_ID('CW2.sp_DeleteUser','P')          IS NOT NULL DROP PROCEDURE CW2.sp_DeleteUser;
IF OBJECT_ID('CW2.sp_GetActivities','P')       IS NOT NULL DROP PROCEDURE CW2.sp_GetActivities;
IF OBJECT_ID('CW2.sp_AddUserActivity','P')     IS NOT NULL DROP PROCEDURE CW2.sp_AddUserActivity;
IF OBJECT_ID('CW2.sp_RemoveUserActivity','P')  IS NOT NULL DROP PROCEDURE CW2.sp_RemoveUserActivity;
IF OBJECT_ID('CW2.UserActivities','U')         IS NOT NULL DROP TABLE CW2.UserActivities;
IF OBJECT_ID('CW2.Users','U')                  IS NOT NULL DROP TABLE CW2.Users;
IF OBJECT_ID('CW2.Activities','U')             IS NOT NULL DROP TABLE CW2.Activities;
IF OBJECT_ID('CW2.Roles','U')                  IS NOT NULL DROP TABLE CW2.Roles;
GO

/* ---------- Tables ---------- */
CREATE TABLE CW2.Roles (
    RoleID   INT IDENTITY(1,1) CONSTRAINT PK_CW2_Roles PRIMARY KEY,
    RoleName NVARCHAR(30) NOT NULL CONSTRAINT UQ_CW2_Roles_RoleName UNIQUE
);

CREATE TABLE CW2.Activities (
    ActivityID   INT IDENTITY(1,1) CONSTRAINT PK_CW2_Activities PRIMARY KEY,
    ActivityName NVARCHAR(50) NOT NULL CONSTRAINT UQ_CW2_Activities_Name UNIQUE
);

CREATE TABLE CW2.Users (
    UserID       INT IDENTITY(1,1) CONSTRAINT PK_CW2_Users PRIMARY KEY,
    Username     NVARCHAR(50)  NOT NULL CONSTRAINT UQ_CW2_Users_Username UNIQUE,
    Email        NVARCHAR(254) NULL,
    PasswordHash NVARCHAR(255) NOT NULL,   -- salted PBKDF2 hash produced by the API, never the password
    FirstName    NVARCHAR(50)  NULL,
    LastName     NVARCHAR(50)  NULL,
    Location     NVARCHAR(100) NULL,
    RoleID       INT NOT NULL CONSTRAINT DF_CW2_Users_RoleID DEFAULT 1,   -- 1 = User
    CreatedAt    DATETIME2(0) NOT NULL CONSTRAINT DF_CW2_Users_CreatedAt DEFAULT SYSUTCDATETIME(),
    UpdatedAt    DATETIME2(0) NOT NULL CONSTRAINT DF_CW2_Users_UpdatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT FK_CW2_Users_Roles FOREIGN KEY (RoleID) REFERENCES CW2.Roles(RoleID),
    CONSTRAINT CK_CW2_Users_Username CHECK (LEN(LTRIM(RTRIM(Username))) > 0),
    CONSTRAINT CK_CW2_Users_Email CHECK (Email IS NULL OR Email LIKE '%_@_%._%')
);

-- Email must be unique, but several members may have no email.
CREATE UNIQUE INDEX UX_CW2_Users_Email ON CW2.Users(Email) WHERE Email IS NOT NULL;

CREATE TABLE CW2.UserActivities (
    UserID     INT NOT NULL,
    ActivityID INT NOT NULL,
    AddedAt    DATETIME2(0) NOT NULL CONSTRAINT DF_CW2_UserActivities_AddedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_CW2_UserActivities PRIMARY KEY (UserID, ActivityID),
    CONSTRAINT FK_CW2_UA_Users FOREIGN KEY (UserID)
        REFERENCES CW2.Users(UserID) ON DELETE CASCADE,
    CONSTRAINT FK_CW2_UA_Activities FOREIGN KEY (ActivityID)
        REFERENCES CW2.Activities(ActivityID)
);

-- Audit trail. UserID is deliberately NOT a foreign key so the log survives deletion.
-- Minimal data only: no email, names, location or password hash.
IF OBJECT_ID('CW2.UserLog','U') IS NULL
CREATE TABLE CW2.UserLog (
    LogID    BIGINT IDENTITY(1,1) CONSTRAINT PK_CW2_UserLog PRIMARY KEY,
    UserID   INT NOT NULL,
    Username NVARCHAR(50) NOT NULL,
    RoleName NVARCHAR(30) NULL,
    Action   NVARCHAR(10) NOT NULL,
    LoggedAt DATETIME2(3) NOT NULL CONSTRAINT DF_CW2_UserLog_LoggedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_CW2_UserLog_Action CHECK (Action IN ('INSERT','UPDATE','DELETE'))
);
GO

/* ---------- Seed data ----------
   Users are created through the API (so passwords are hashed properly).
   The first administrator is promoted with sp_SetUserRole, see the README. */
INSERT INTO CW2.Roles (RoleName) VALUES ('User'), ('Administrator');

INSERT INTO CW2.Activities (ActivityName) VALUES
 ('Hiking'), ('Walking'), ('Running'), ('Cycling'), ('Bird Watching'), ('Photography');
GO

/* ---------- View: never exposes PasswordHash ---------- */
CREATE VIEW CW2.vw_UserProfile
AS
SELECT u.UserID,
       u.Username,
       u.Email,
       u.FirstName,
       u.LastName,
       u.Location,
       r.RoleName,
       u.CreatedAt,
       u.UpdatedAt,
       STUFF((SELECT ', ' + a.ActivityName
              FROM CW2.UserActivities ua
              JOIN CW2.Activities a ON a.ActivityID = ua.ActivityID
              WHERE ua.UserID = u.UserID
              ORDER BY a.ActivityName
              FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS PreferredActivities
FROM CW2.Users u
JOIN CW2.Roles r ON r.RoleID = u.RoleID;
GO

/* ---------- Triggers (audit) ---------- */
CREATE TRIGGER CW2.trg_Users_AfterInsert ON CW2.Users AFTER INSERT AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO CW2.UserLog (UserID, Username, RoleName, Action)
    SELECT i.UserID, i.Username, r.RoleName, 'INSERT'
    FROM inserted i JOIN CW2.Roles r ON r.RoleID = i.RoleID;
END;
GO

CREATE TRIGGER CW2.trg_Users_AfterUpdate ON CW2.Users AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO CW2.UserLog (UserID, Username, RoleName, Action)
    SELECT i.UserID, i.Username, r.RoleName, 'UPDATE'
    FROM inserted i JOIN CW2.Roles r ON r.RoleID = i.RoleID;
END;
GO

CREATE TRIGGER CW2.trg_Users_AfterDelete ON CW2.Users AFTER DELETE AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO CW2.UserLog (UserID, Username, RoleName, Action)
    SELECT d.UserID, d.Username, r.RoleName, 'DELETE'
    FROM deleted d JOIN CW2.Roles r ON r.RoleID = d.RoleID;
END;
GO

/* ---------- Stored procedures ----------
   Custom error numbers (mapped to HTTP status codes by the API):
   50001 user not found, 50002 activity not found, 50003 link not found,
   50004 role not found. Duplicate keys raise 2627 / 2601 from SQL Server. */

CREATE PROCEDURE CW2.sp_CreateUser
    @Username     NVARCHAR(50),
    @PasswordHash NVARCHAR(255),
    @Email        NVARCHAR(254) = NULL,
    @FirstName    NVARCHAR(50)  = NULL,
    @LastName     NVARCHAR(50)  = NULL,
    @Location     NVARCHAR(100) = NULL,
    @NewUserID    INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- RoleID is not a parameter: new members are always 'User' (default 1).
        INSERT INTO CW2.Users (Username, Email, PasswordHash, FirstName, LastName, Location)
        VALUES (@Username, @Email, @PasswordHash, @FirstName, @LastName, @Location);
        SET @NewUserID = SCOPE_IDENTITY();
    END TRY
    BEGIN CATCH
        SET @NewUserID = NULL;
        THROW;
    END CATCH
END;
GO

CREATE PROCEDURE CW2.sp_GetUser
    @UserID INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM CW2.vw_UserProfile
    WHERE (@UserID IS NULL OR UserID = @UserID);
END;
GO

-- Used only by login. The only place the hash is read back.
CREATE PROCEDURE CW2.sp_GetLoginDetails
    @Username NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT u.UserID, u.Username, u.PasswordHash, r.RoleName
    FROM CW2.Users u JOIN CW2.Roles r ON r.RoleID = u.RoleID
    WHERE u.Username = @Username;
END;
GO

-- NULL parameters leave the existing value unchanged.
CREATE PROCEDURE CW2.sp_UpdateUser
    @UserID    INT,
    @Username  NVARCHAR(50)  = NULL,
    @Email     NVARCHAR(254) = NULL,
    @FirstName NVARCHAR(50)  = NULL,
    @LastName  NVARCHAR(50)  = NULL,
    @Location  NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM CW2.Users WHERE UserID = @UserID)
            THROW 50001, 'User not found.', 1;

        UPDATE CW2.Users
        SET Username  = COALESCE(@Username,  Username),
            Email     = COALESCE(@Email,     Email),
            FirstName = COALESCE(@FirstName, FirstName),
            LastName  = COALESCE(@LastName,  LastName),
            Location  = COALESCE(@Location,  Location),
            UpdatedAt = SYSUTCDATETIME()
        WHERE UserID = @UserID;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO

CREATE PROCEDURE CW2.sp_SetUserRole
    @UserID INT,
    @RoleID INT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM CW2.Users WHERE UserID = @UserID)
            THROW 50001, 'User not found.', 1;
        IF NOT EXISTS (SELECT 1 FROM CW2.Roles WHERE RoleID = @RoleID)
            THROW 50004, 'Role not found.', 1;

        UPDATE CW2.Users SET RoleID = @RoleID, UpdatedAt = SYSUTCDATETIME()
        WHERE UserID = @UserID;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO

CREATE PROCEDURE CW2.sp_DeleteUser
    @UserID INT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM CW2.Users WHERE UserID = @UserID)
            THROW 50001, 'User not found.', 1;

        DELETE FROM CW2.Users WHERE UserID = @UserID;   -- activities cascade, trigger logs it
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO

CREATE PROCEDURE CW2.sp_GetActivities
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ActivityID, ActivityName FROM CW2.Activities ORDER BY ActivityName;
END;
GO

CREATE PROCEDURE CW2.sp_AddUserActivity
    @UserID     INT,
    @ActivityID INT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM CW2.Users WHERE UserID = @UserID)
            THROW 50001, 'User not found.', 1;
        IF NOT EXISTS (SELECT 1 FROM CW2.Activities WHERE ActivityID = @ActivityID)
            THROW 50002, 'Activity not found.', 1;

        INSERT INTO CW2.UserActivities (UserID, ActivityID) VALUES (@UserID, @ActivityID);
    END TRY
    BEGIN CATCH
        THROW;   -- a duplicate raises 2627 (primary key violation)
    END CATCH
END;
GO

CREATE PROCEDURE CW2.sp_RemoveUserActivity
    @UserID     INT,
    @ActivityID INT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        DELETE FROM CW2.UserActivities WHERE UserID = @UserID AND ActivityID = @ActivityID;
        IF @@ROWCOUNT = 0
            THROW 50003, 'Activity is not linked to this user.', 1;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO

/* ---------- Least privilege for the API (optional, needs rights to create roles) ----------
   The API should connect as a database user that can only EXECUTE procedures.
   Ownership chaining lets the procedures reach the tables on its behalf.

   IF DATABASE_PRINCIPAL_ID('CW2_ApiRole') IS NULL CREATE ROLE CW2_ApiRole;
   GRANT EXECUTE ON SCHEMA::CW2 TO CW2_ApiRole;
   DENY SELECT, INSERT, UPDATE, DELETE ON SCHEMA::CW2 TO CW2_ApiRole;
   -- ALTER ROLE CW2_ApiRole ADD MEMBER [your_api_database_user];
*/
GO
