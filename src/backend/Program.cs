using Microsoft.EntityFrameworkCore;
using NameCollector.Api.Data;
using NameCollector.Api.Models;

var builder = WebApplication.CreateBuilder(args);

var connectionString = builder.Configuration.GetConnectionString("DefaultConnection")
    ?? throw new InvalidOperationException("Connection string 'DefaultConnection' not found.");

builder.Services.AddDbContext<AppDbContext>(options =>
    options.UseSqlServer(connectionString, sqlOptions =>
        sqlOptions.EnableRetryOnFailure(
            maxRetryCount: 5,
            maxRetryDelay: TimeSpan.FromSeconds(10),
            errorNumbersToAdd: null)));

var app = builder.Build();

// Apply EF Core migrations automatically on startup
using (var scope = app.Services.CreateScope())
{
    var logger = scope.ServiceProvider.GetRequiredService<ILogger<Program>>();
    try
    {
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        await db.Database.MigrateAsync();
        logger.LogInformation("Database migrations applied successfully.");
    }
    catch (Exception ex)
    {
        logger.LogCritical(ex, "Database migration failed on startup.");
        throw;
    }
}

app.UseDefaultFiles();
app.UseStaticFiles();

// Helper to extract user email from Azure App Service Easy Auth headers
static string GetCurrentUserEmail(HttpContext context, IHostEnvironment env)
{
    var principalName = context.Request.Headers["X-MS-CLIENT-PRINCIPAL-NAME"].FirstOrDefault();
    if (!string.IsNullOrWhiteSpace(principalName))
    {
        return principalName.Trim();
    }

    if (env.IsDevelopment())
    {
        return "local-dev@contoso.com";
    }

    return string.Empty;
}

var api = app.MapGroup("/api");

api.MapGet("/me", (HttpContext context, IHostEnvironment env) =>
{
    var email = GetCurrentUserEmail(context, env);
    if (string.IsNullOrEmpty(email))
    {
        return Results.Unauthorized();
    }
    return Results.Ok(new { email });
});

api.MapGet("/names", async (AppDbContext db, CancellationToken ct) =>
{
    var entries = await db.UserEntries
        .OrderByDescending(e => e.CreatedAt)
        .Take(100)
        .Select(e => new
        {
            e.Id,
            e.Name,
            e.SubmittedByEmail,
            e.CreatedAt
        })
        .ToListAsync(ct);

    return Results.Ok(entries);
});

api.MapPost("/names", async (CreateNameRequest request, HttpContext context, IHostEnvironment env, AppDbContext db, CancellationToken ct) =>
{
    var email = GetCurrentUserEmail(context, env);
    if (string.IsNullOrEmpty(email))
    {
        return Results.Unauthorized();
    }

    var cleanName = request.Name?.Trim();
    if (string.IsNullOrWhiteSpace(cleanName) || cleanName.Length > 100)
    {
        return Results.BadRequest(new { error = "Name is required and must be 100 characters or fewer." });
    }

    var entry = new UserEntry
    {
        Name = cleanName,
        SubmittedByEmail = email,
        CreatedAt = DateTimeOffset.UtcNow
    };

    db.UserEntries.Add(entry);
    await db.SaveChangesAsync(ct);

    return Results.Created($"/api/names/{entry.Id}", new
    {
        entry.Id,
        entry.Name,
        entry.SubmittedByEmail,
        entry.CreatedAt
    });
});

// SPA Fallback for client-side routing
app.MapFallbackToFile("index.html");

app.Run();

public sealed record CreateNameRequest(string? Name);
