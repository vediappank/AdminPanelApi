using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.Platform.Infrastructure.Data;
using RenewalTracker.PlatformApi.Filters;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Branches of one company (head office + sub-branches), kept in the company's own database (dbo.Branches) and shown
/// in its Business Panel after login. Tenant Control Center &gt; Branches.
///   GET  api/platform/tenants/{id}/branches
///   POST api/platform/tenants/{id}/branches                  add a branch (+ optional first user)
///   PUT  api/platform/tenants/{id}/branches/{branchId}       edit / deactivate (+ optional first user for a branch without users)
/// The first user gets a password entered here (min. 8 characters), exactly like the owner on Provision tenant.
/// </summary>
[ApiController]
[Route("api/platform/tenants/{tenantId:int}/branches")]
[RequirePlatformModule("TENANTS_LIST", "TENANT_MODULES", "TENANT_MODULE_CATALOG")]
public class PlatformTenantBranchesController : ControllerBase
{
    private readonly PlatformDbContext _db;
    private readonly ITenantDatabaseService _databases;

    public PlatformTenantBranchesController(PlatformDbContext db, ITenantDatabaseService databases)
    {
        _db = db;
        _databases = databases;
    }

    public class SaveBranchRequest
    {
        public string? Code { get; set; }
        public string? Name { get; set; }
        public string? Phone { get; set; }
        public string? Email { get; set; }
        public string? Address { get; set; }
        public string? TrackerPrefix { get; set; }
        public bool? IsActive { get; set; }
        /// <summary>First user of the branch - leave all empty to save the branch only.</summary>
        public string? UserFirstName { get; set; }
        public string? UserLastName { get; set; }
        public string? UserEmail { get; set; }
        public string? UserPassword { get; set; }
    }

    public class BranchResult
    {
        public bool Success { get; set; }
        public string? Message { get; set; }
        public TenantBranches? Branches { get; set; }
    }

    [HttpGet]
    public async Task<ActionResult<TenantBranches>> Get(int tenantId, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        return Ok(await _databases.GetBranchesAsync(tenantId, ct));
    }

    [HttpPost]
    public Task<ActionResult<BranchResult>> Create(int tenantId, SaveBranchRequest request, CancellationToken ct)
        => SaveAsync(tenantId, null, request, ct);

    [HttpPut("{branchId:int}")]
    public Task<ActionResult<BranchResult>> Update(int tenantId, int branchId, SaveBranchRequest request, CancellationToken ct)
        => SaveAsync(tenantId, branchId, request, ct);

    private async Task<ActionResult<BranchResult>> SaveAsync(int tenantId, int? branchId, SaveBranchRequest request, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        var wantsUser = !string.IsNullOrWhiteSpace(request.UserEmail) || !string.IsNullOrWhiteSpace(request.UserFirstName) || !string.IsNullOrWhiteSpace(request.UserPassword);
        var first = wantsUser
            ? new TenantOwnerLogin(request.UserFirstName ?? string.Empty, request.UserLastName, request.UserEmail ?? string.Empty, request.UserPassword ?? string.Empty)
            : null;
        var result = await _databases.SaveBranchAsync(tenantId, branchId,
            new TenantBranchSave(request.Code, request.Name, request.Phone, request.Email, request.Address, request.TrackerPrefix, request.IsActive), first, ct);
        var body = new BranchResult { Success = result.Success, Message = result.Message, Branches = await _databases.GetBranchesAsync(tenantId, ct) };
        return result.Success ? Ok(body) : BadRequest(body);
    }
}
