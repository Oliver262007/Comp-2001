/* CW2 SQL tests - run after CW2_schema.sql. Take screenshots of each result for the report.
   The hashes below are dummy text, not real password hashes. */
SET NOCOUNT ON;
GO

-- T1: create (expect row counts to go up by one, and an INSERT log row)
SELECT COUNT(*) AS UsersBefore FROM CW2.Users;
DECLARE @NewID INT;
EXEC CW2.sp_CreateUser @Username = 'NewHiker99', @PasswordHash = 'dummy-hash-1', @NewUserID = @NewID OUTPUT;
SELECT @NewID AS NewUserID;
SELECT COUNT(*) AS UsersAfter FROM CW2.Users;
SELECT * FROM CW2.UserLog ORDER BY LogID;
GO

-- T2: read one and all (PasswordHash must not appear)
DECLARE @id INT = (SELECT UserID FROM CW2.Users WHERE Username = 'NewHiker99');
EXEC CW2.sp_GetUser @UserID = @id;
EXEC CW2.sp_GetUser;
GO

-- T3: update (expect new Email/Location, later UpdatedAt, UPDATE log row)
DECLARE @id INT = (SELECT UserID FROM CW2.Users WHERE Username = 'NewHiker99');
EXEC CW2.sp_UpdateUser @UserID = @id, @Email = 'newhiker@example.com', @Location = 'Plymouth';
SELECT * FROM CW2.vw_UserProfile WHERE UserID = @id;
GO

-- T4: activities (add two, view shows them)
DECLARE @id INT = (SELECT UserID FROM CW2.Users WHERE Username = 'NewHiker99');
EXEC CW2.sp_AddUserActivity @UserID = @id, @ActivityID = 1;
EXEC CW2.sp_AddUserActivity @UserID = @id, @ActivityID = 2;
SELECT UserID, Username, PreferredActivities FROM CW2.vw_UserProfile WHERE UserID = @id;
GO

-- T5: duplicate email must fail (expect error 2601)
BEGIN TRY
    DECLARE @dupID INT;
    EXEC CW2.sp_CreateUser @Username = 'Duplicate1', @PasswordHash = 'dummy-hash-2',
         @Email = 'newhiker@example.com', @NewUserID = @dupID OUTPUT;
END TRY
BEGIN CATCH
    SELECT ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage;
END CATCH
GO

-- T6: delete (user and activities go to 0, DELETE log row remains, log has no email)
DECLARE @id INT = (SELECT UserID FROM CW2.Users WHERE Username = 'NewHiker99');
EXEC CW2.sp_DeleteUser @UserID = @id;
SELECT COUNT(*) AS UsersLeft FROM CW2.Users WHERE UserID = @id;
SELECT COUNT(*) AS ActivitiesLeft FROM CW2.UserActivities WHERE UserID = @id;
SELECT * FROM CW2.UserLog ORDER BY LogID;
GO

-- T7: deleting a missing user fails cleanly (expect 50001)
BEGIN TRY
    EXEC CW2.sp_DeleteUser @UserID = -1;
END TRY
BEGIN CATCH
    SELECT ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage;
END CATCH
GO
