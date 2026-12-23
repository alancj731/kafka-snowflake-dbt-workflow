# Event generator as a run-to-completion container (Cloud Run job).
#   podman build -t event-generator generator/        # docker works the same
#   podman run --rm -e SIMULATION_START=2026-12-01T00:00:00Z event-generator --dry-run
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src
COPY src/EventGenerator/EventGenerator.csproj .
RUN dotnet restore
COPY src/EventGenerator/ .
RUN dotnet publish -c Release --no-restore -o /app

FROM mcr.microsoft.com/dotnet/runtime:10.0
WORKDIR /app
COPY --from=build /app .
USER $APP_UID
ENTRYPOINT ["dotnet", "EventGenerator.dll"]
