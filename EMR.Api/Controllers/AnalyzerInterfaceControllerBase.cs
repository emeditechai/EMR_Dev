using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace EMR.Api.Controllers;

public abstract class AnalyzerInterfaceControllerBase : ControllerBase
{
    // The analyser procedures THROW 50001 for a rule the user can fix (duplicate code, bad port ...): return it as a 400 with the text.
    protected async Task<IActionResult> Run(Func<Task<IActionResult>> action)
    {
        try
        {
            return await action();
        }
        catch (SqlException ex) when (ex.Number == 50001)
        {
            return BadRequest(new { message = ex.Message });
        }
    }
}
