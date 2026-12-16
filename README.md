# ProfileService

COMP2001 Information Management and Retrieval, Coursework 2 (CW2). Author: Oliver Heale.

A REST microservice for the Trail Application. It manages member profiles and the activities members prefer (for example Hiking or Cycling). Data lives in Microsoft SQL Server under the `CW2` schema. The API only talks to the database through stored procedures.

- **GitHub username:** `Oliver262007` (repository: https://github.com/Oliver262007/Comp-2001)
- **Docker image:** `<DOCKERHUB_USER>/profileservice:1.0` (replace `<DOCKERHUB_USER>` with the Docker Hub account name in the commands below)

## What it does

| Method | Path | Who can call it | What it does |
|---|---|---|---|
| GET | `/health` | Anyone | Health check |
| POST | `/api/auth/register` | Anyone | Create a member (always role `User`) |
| POST | `/api/auth/login` | Anyone | Returns a JWT |
| GET | `/api/users` | Administrator | List all profiles |
| GET | `/api/users/{id}` | Owner or Administrator | Read one profile |
| PUT | `/api/users/{id}` | Owner or Administrator | Update name, email, username, location |
| PUT | `/api/users/{id}/role` | Administrator | Change a member's role |
| DELETE | `/api/users/{id}` | Owner or Administrator | Delete a profile and its activities |
| GET | `/api/activities` | Signed-in member | List the available activities |
| PUT | `/api/users/{id}/activities/{activityId}` | Owner or Administrator | Add a preferred activity |
| DELETE | `/api/users/{id}/activities/{activityId}` | Owner or Administrator | Remove a preferred activity |

Send the token as `Authorization: Bearer <token>`.

## Repository layout

```
src/ProfileService/   ASP.NET Core minimal API (C#, .NET 10)
sql/CW2_schema.sql    Schema, tables, view, triggers, stored procedures
sql/CW2_tests.sql     SQL tests (take screenshots for the report)
tests/smoke-test.sh   End-to-end HTTP checks against a running service
docs/                 UML use case diagram and logical ERD
Dockerfile            Multi-stage build, runs as a non-root user
.env.example          Names of the required environment variables
```

## 1. Set up the database

1. Connect to the allocated Microsoft SQL Server in Azure Data Studio or SSMS.
2. Run `sql/CW2_schema.sql`. It is safe to run again; the audit table `CW2.UserLog` is kept between runs.
3. Run `sql/CW2_tests.sql` (tests T1 to T7: create, read, update, activities, duplicate email, delete, delete a missing user). The report shows the results.
4. Optional but recommended: create a database user for the API and give it only `EXECUTE` on the `CW2` schema (the commented block at the end of the schema script).

## 2. Configure

Copy `.env.example` to `.env` and fill it in. `.env` is git-ignored. Do not commit real credentials.

| Variable | Meaning |
|---|---|
| `ConnectionStrings__Default` | SQL Server connection string |
| `Jwt__Key` | Secret used to sign tokens, at least 32 characters |

## 3. Run

With Docker:

```bash
docker build -t profileservice .
docker run --rm -p 8080:8080 --env-file .env profileservice
```

From the Docker Hub image:

```bash
docker pull <DOCKERHUB_USER>/profileservice:1.0
docker run --rm -p 8080:8080 --env-file .env <DOCKERHUB_USER>/profileservice:1.0
```

Without Docker (needs the .NET 10 SDK):

```bash
export $(grep -v '^#' .env | xargs)
dotnet run --project src/ProfileService
```

Then check `http://localhost:8080/health`.

## 4. Try it

```bash
curl -X POST localhost:8080/api/auth/register -H 'Content-Type: application/json' \
  -d '{"username":"ada","password":"a-long-password","email":"ada@example.com"}'

curl -X POST localhost:8080/api/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"ada","password":"a-long-password"}'
```

To run all the checks: `bash tests/smoke-test.sh http://localhost:8080` (23 checks; prints PASS or FAIL for each. Register and login are rate limited to 10 requests a minute, so wait a minute before running it again.)

### Making the first administrator

Registration never creates administrators. Promote one account directly in SQL:

```sql
EXEC CW2.sp_SetUserRole @UserID = 1, @RoleID = 2;
```

## 5. Publish the image to Docker Hub

```bash
docker login
docker tag profileservice <DOCKERHUB_USER>/profileservice:1.0
docker push <DOCKERHUB_USER>/profileservice:1.0
# prove it works from a clean pull
docker rmi <DOCKERHUB_USER>/profileservice:1.0
docker pull <DOCKERHUB_USER>/profileservice:1.0
```

## Security and privacy summary

- Passwords are stored only as salted PBKDF2-SHA256 hashes. The hash is never returned by the API.
- The API validates input, then calls stored procedures with parameters, so there is no string-built SQL.
- Members can read and change only their own data. Roles cannot be set by registration or profile updates.
- The audit table keeps only the user id, username, role and action, so it can be kept after a profile is deleted without keeping personal details.
- Secrets are read from environment variables. The container runs as a non-root user.
- Register and login are rate limited.

## Known limitations

- The container serves HTTP. Put it behind a reverse proxy that provides HTTPS before real use.
- Tokens cannot be revoked before they expire (30 minutes by default).
- No automated unit tests yet; testing is by SQL scripts and `tests/smoke-test.sh`, which need a live database.
- The register/login rate limit is one window shared by all callers. It should be partitioned per client IP, otherwise one caller can use up the limit for everyone.
- A role change only takes effect when the member's current token expires.
- The audit log (`CW2.UserLog`) does not record which administrator made a change, and has no retention period yet.
- NuGet package versions float in `ProfileService.csproj`; pin them for repeatable builds.
