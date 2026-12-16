using System.Data;
using System.Security.Claims;
using System.Text;
using Dapper;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.Data.SqlClient;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using ProfileService;

var builder = WebApplication.CreateBuilder(args);

// ---- Configuration: secrets come from environment variables, never from the repo ----
var connStr = builder.Configuration.GetConnectionString("Default");
var jwtKey = builder.Configuration["Jwt:Key"];
if (string.IsNullOrWhiteSpace(connStr) || string.IsNullOrWhiteSpace(jwtKey) || Encoding.UTF8.GetByteCount(jwtKey) < 32)
    throw new InvalidOperationException(
        "Set ConnectionStrings__Default and Jwt__Key (at least 32 bytes) as environment variables.");

var issuer = builder.Configuration["Jwt:Issuer"] ?? "ProfileService";
var audience = builder.Configuration["Jwt:Audience"] ?? "TrailApp";
var expiryMinutes = int.TryParse(builder.Configuration["Jwt:ExpiryMinutes"], out var m) ? m : 30;
var signingKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwtKey));

builder.Services.AddSingleton(new Db(connStr));

builder.Services
    .AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
    .AddJwtBearer(o =>
    {
        o.TokenValidationParameters = new TokenValidationParameters
        {
            ValidateIssuer = true, ValidIssuer = issuer,
            ValidateAudience = true, ValidAudience = audience,
            ValidateIssuerSigningKey = true, IssuerSigningKey = signingKey,
            ValidateLifetime = true, ClockSkew = TimeSpan.FromMinutes(1),
            NameClaimType = "sub", RoleClaimType = "role"
        };
    });
builder.Services.AddAuthorizationBuilder()
    .AddPolicy("Admin", p => p.RequireRole("Administrator"));

// Slow down password guessing on register/login
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    o.AddFixedWindowLimiter("auth", opt =>
    {
        opt.PermitLimit = 10;
        opt.Window = TimeSpan.FromMinutes(1);
    });
});

var app = builder.Build();

// ---- Middleware ----
app.Use(async (ctx, next) =>
{
    ctx.Response.Headers["X-Content-Type-Options"] = "nosniff";
    ctx.Response.Headers["Cache-Control"] = "no-store";
    await next();
});

// Map database errors to clean HTTP responses. Raw SQL errors are never sent to the client.
app.Use(async (ctx, next) =>
{
    try { await next(); }
    catch (SqlException ex) when (ex.Number is 50001 or 50002 or 50003 or 50004)
    {
        ctx.Response.StatusCode = StatusCodes.Status404NotFound;
        await ctx.Response.WriteAsJsonAsync(new { error = "Not found." });
    }
    catch (SqlException ex) when (ex.Number is 2627 or 2601)
    {
        ctx.Response.StatusCode = StatusCodes.Status409Conflict;
        await ctx.Response.WriteAsJsonAsync(new { error = "That value already exists." });
    }
    catch (Exception ex)
    {
        app.Logger.LogError(ex, "Unhandled error on {Path}", ctx.Request.Path.Value);
        ctx.Response.StatusCode = StatusCodes.Status500InternalServerError;
        await ctx.Response.WriteAsJsonAsync(new { error = "Something went wrong." });
    }
});

app.UseRateLimiter();
app.UseAuthentication();
app.UseAuthorization();

// ---- Helpers ----
static bool IsSelfOrAdmin(ClaimsPrincipal u, int id) =>
    u.IsInRole("Administrator") || u.FindFirstValue("sub") == id.ToString();

string CreateToken(LoginRow user)
{
    var descriptor = new SecurityTokenDescriptor
    {
        Subject = new ClaimsIdentity(new[]
        {
            new Claim("sub", user.UserID.ToString()),
            new Claim("role", user.RoleName)
        }),
        Issuer = issuer,
        Audience = audience,
        Expires = DateTime.UtcNow.AddMinutes(expiryMinutes),
        SigningCredentials = new SigningCredentials(signingKey, SecurityAlgorithms.HmacSha256)
    };
    return new JsonWebTokenHandler().CreateToken(descriptor);
}

// Verified against a dummy hash when the username does not exist, so response time
// does not reveal which usernames are registered.
var dummyHash = PasswordHasher.Hash("not-a-real-password");

// ---- Endpoints ----
app.MapGet("/health", () => Results.Ok(new { status = "ok" }));

var auth = app.MapGroup("/api/auth").RequireRateLimiting("auth");

auth.MapPost("/register", async (RegisterRequest req, Db db) =>
{
    var error = Validation.ValidateRegister(req);
    if (error is not null) return Results.BadRequest(new { error });

    var p = new DynamicParameters();
    p.Add("@Username", req.Username!.Trim());
    p.Add("@PasswordHash", PasswordHasher.Hash(req.Password!));
    p.Add("@Email", string.IsNullOrWhiteSpace(req.Email) ? null : req.Email.Trim());
    p.Add("@FirstName", req.FirstName);
    p.Add("@LastName", req.LastName);
    p.Add("@Location", req.Location);
    p.Add("@NewUserID", dbType: DbType.Int32, direction: ParameterDirection.Output);

    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_CreateUser", p, commandType: CommandType.StoredProcedure);
    var id = p.Get<int>("@NewUserID");
    return Results.Created($"/api/users/{id}", new { userId = id });
});

auth.MapPost("/login", async (LoginRequest req, Db db) =>
{
    if (string.IsNullOrWhiteSpace(req.Username) || string.IsNullOrEmpty(req.Password))
        return Results.BadRequest(new { error = "Username and password are required." });

    await using var conn = await db.OpenAsync();
    var row = (await conn.QueryAsync<LoginRow>("CW2.sp_GetLoginDetails",
        new { Username = req.Username.Trim() }, commandType: CommandType.StoredProcedure)).FirstOrDefault();

    var ok = PasswordHasher.Verify(req.Password, row?.PasswordHash ?? dummyHash);
    if (row is null || !ok)
        return Results.Json(new { error = "Invalid username or password." },
            statusCode: StatusCodes.Status401Unauthorized);

    return Results.Ok(new { token = CreateToken(row), expiresInMinutes = expiryMinutes });
});

var users = app.MapGroup("/api/users").RequireAuthorization();

users.MapGet("/", async (Db db) =>
{
    await using var conn = await db.OpenAsync();
    var rows = await conn.QueryAsync<UserProfileDto>("CW2.sp_GetUser",
        new { UserID = (int?)null }, commandType: CommandType.StoredProcedure);
    return Results.Ok(rows);
}).RequireAuthorization("Admin");

users.MapGet("/{id:int}", async (int id, ClaimsPrincipal user, Db db) =>
{
    if (!IsSelfOrAdmin(user, id)) return Results.Forbid();
    await using var conn = await db.OpenAsync();
    var row = (await conn.QueryAsync<UserProfileDto>("CW2.sp_GetUser",
        new { UserID = id }, commandType: CommandType.StoredProcedure)).FirstOrDefault();
    return row is null ? Results.NotFound() : Results.Ok(row);
});

users.MapPut("/{id:int}", async (int id, UpdateUserRequest req, ClaimsPrincipal user, Db db) =>
{
    if (!IsSelfOrAdmin(user, id)) return Results.Forbid();
    var error = Validation.ValidateUpdate(req);
    if (error is not null) return Results.BadRequest(new { error });

    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_UpdateUser", new
    {
        UserID = id,
        Username = req.Username?.Trim(),
        req.Email,
        req.FirstName,
        req.LastName,
        req.Location
    }, commandType: CommandType.StoredProcedure);
    return Results.NoContent();
});

users.MapPut("/{id:int}/role", async (int id, RoleRequest req, Db db) =>
{
    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_SetUserRole", new { UserID = id, RoleID = req.RoleId },
        commandType: CommandType.StoredProcedure);
    return Results.NoContent();
}).RequireAuthorization("Admin");

users.MapDelete("/{id:int}", async (int id, ClaimsPrincipal user, Db db) =>
{
    if (!IsSelfOrAdmin(user, id)) return Results.Forbid();
    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_DeleteUser", new { UserID = id }, commandType: CommandType.StoredProcedure);
    return Results.NoContent();
});

users.MapPut("/{id:int}/activities/{activityId:int}", async (int id, int activityId, ClaimsPrincipal user, Db db) =>
{
    if (!IsSelfOrAdmin(user, id)) return Results.Forbid();
    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_AddUserActivity", new { UserID = id, ActivityID = activityId },
        commandType: CommandType.StoredProcedure);
    return Results.NoContent();
});

users.MapDelete("/{id:int}/activities/{activityId:int}", async (int id, int activityId, ClaimsPrincipal user, Db db) =>
{
    if (!IsSelfOrAdmin(user, id)) return Results.Forbid();
    await using var conn = await db.OpenAsync();
    await conn.ExecuteAsync("CW2.sp_RemoveUserActivity", new { UserID = id, ActivityID = activityId },
        commandType: CommandType.StoredProcedure);
    return Results.NoContent();
});

app.MapGet("/api/activities", async (Db db) =>
{
    await using var conn = await db.OpenAsync();
    var rows = await conn.QueryAsync<ActivityDto>("CW2.sp_GetActivities", commandType: CommandType.StoredProcedure);
    return Results.Ok(rows);
}).RequireAuthorization();

app.Run();

/// <summary>Opens SQL Server connections. The connection string is read once from configuration.</summary>
public sealed class Db(string connectionString)
{
    public async Task<SqlConnection> OpenAsync()
    {
        var conn = new SqlConnection(connectionString);
        await conn.OpenAsync();
        return conn;
    }
}
