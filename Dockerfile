# ---- Build stage ----
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src
COPY src/ProfileService/ProfileService.csproj src/ProfileService/
RUN dotnet restore src/ProfileService/ProfileService.csproj
COPY src/ src/
RUN dotnet publish src/ProfileService/ProfileService.csproj -c Release -o /app/publish --no-restore

# ---- Runtime stage (smaller image, runs as a non-root user) ----
FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS final
WORKDIR /app
COPY --from=build /app/publish .
ENV ASPNETCORE_URLS=http://+:8080
EXPOSE 8080
USER $APP_UID
ENTRYPOINT ["dotnet", "ProfileService.dll"]
