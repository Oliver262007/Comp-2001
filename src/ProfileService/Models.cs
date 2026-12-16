namespace ProfileService;

// Requests
public record RegisterRequest(string? Username, string? Password, string? Email,
                              string? FirstName, string? LastName, string? Location);
public record LoginRequest(string? Username, string? Password);
public record UpdateUserRequest(string? Username, string? Email,
                                string? FirstName, string? LastName, string? Location);
public record RoleRequest(int RoleId);

// Rows returned by stored procedures (property names match the column names)
public record UserProfileDto(int UserID, string Username, string? Email, string? FirstName,
                             string? LastName, string? Location, string RoleName,
                             DateTime CreatedAt, DateTime UpdatedAt, string? PreferredActivities);
public record LoginRow(int UserID, string Username, string PasswordHash, string RoleName);
public record ActivityDto(int ActivityID, string ActivityName);
