using System.ComponentModel.DataAnnotations;

namespace EMR.Web.Models.Entities;

public class AreaMaster
{
    public int AreaId { get; set; }

    [Required, MaxLength(20)]
    public string AreaCode { get; set; } = string.Empty;

    [Required, MaxLength(100)]
    public string AreaName { get; set; } = string.Empty;

    public int CityId { get; set; }
    public CityMaster? City { get; set; }

    /// <summary>SQLScripts/2680: the area's PIN; typing it on a patient form fills the city and area.</summary>
    public string? Pincode { get; set; }

    public bool IsActive { get; set; } = true;
    public int? CreatedBy { get; set; }
    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public int? ModifiedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }
}
