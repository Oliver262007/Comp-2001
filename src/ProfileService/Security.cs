using System.Net.Mail;
using System.Security.Cryptography;

namespace ProfileService;

/// <summary>Salted PBKDF2-SHA256 password hashing. Stored as "v1.iterations.salt.hash".</summary>
public static class PasswordHasher
{
    private const int SaltSize = 16;
    private const int HashSize = 32;
    private const int Iterations = 600_000;   // OWASP guidance for PBKDF2-HMAC-SHA256

    public static string Hash(string password)
    {
        var salt = RandomNumberGenerator.GetBytes(SaltSize);
        var hash = Rfc2898DeriveBytes.Pbkdf2(password, salt, Iterations, HashAlgorithmName.SHA256, HashSize);
        return $"v1.{Iterations}.{Convert.ToBase64String(salt)}.{Convert.ToBase64String(hash)}";
    }

    public static bool Verify(string password, string stored)
    {
        var parts = stored.Split('.');
        if (parts.Length != 4 || parts[0] != "v1" || !int.TryParse(parts[1], out var iterations))
            return false;

        try
        {
            var salt = Convert.FromBase64String(parts[2]);
            var expected = Convert.FromBase64String(parts[3]);
            var actual = Rfc2898DeriveBytes.Pbkdf2(password, salt, iterations, HashAlgorithmName.SHA256, expected.Length);
            return CryptographicOperations.FixedTimeEquals(actual, expected);   // constant-time compare
        }
        catch (FormatException)
        {
            return false;
        }
    }
}

/// <summary>Input checks done in the API before anything reaches the database.</summary>
public static class Validation
{
    public static string? ValidateRegister(RegisterRequest r)
    {
        if (string.IsNullOrWhiteSpace(r.Username) || r.Username.Trim().Length is < 3 or > 50)
            return "Username must be 3 to 50 characters.";
        if (string.IsNullOrEmpty(r.Password) || r.Password.Length is < 10 or > 128)
            return "Password must be 10 to 128 characters.";
        return ValidateProfileFields(r.Email, r.FirstName, r.LastName, r.Location);
    }

    public static string? ValidateUpdate(UpdateUserRequest r)
    {
        if (r.Username is not null && r.Username.Trim().Length is < 3 or > 50)
            return "Username must be 3 to 50 characters.";
        return ValidateProfileFields(r.Email, r.FirstName, r.LastName, r.Location);
    }

    private static string? ValidateProfileFields(string? email, string? first, string? last, string? location)
    {
        if (email is not null && (email.Length > 254 || !MailAddress.TryCreate(email, out _)))
            return "Email address is not valid.";
        if (first?.Length > 50 || last?.Length > 50)
            return "Names must be 50 characters or fewer.";
        if (location?.Length > 100)
            return "Location must be 100 characters or fewer.";
        return null;
    }
}
