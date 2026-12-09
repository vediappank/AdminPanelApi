/*
  1) Reminder steps 90 / 60 / 30 / 15 / 7 days (SRS 5C): adds the missing steps to the list a rule can pick from.
     Existing rules are NOT changed: open Control Center > Reminders and tick the steps you want on each rule.
  2) Projects whose tasks are all done but whose Document Renewal Tracker dates are still missing (SRS 5.6):
     used by the daily reminder email and by the red banner on the Projects screen.
  Run AFTER: 2026-10-20_reminder_frequencies.sql, 2026-12-02_projects_escrow.sql. Safe to run more than once.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.ReminderFrequencies', N'U') IS NOT NULL
BEGIN
    IF NOT EXISTS (SELECT 1 FROM dbo.ReminderFrequencies WHERE DaysBefore = 90) INSERT dbo.ReminderFrequencies (FrequencyName, DaysBefore, DisplayOrder) VALUES (N'90 days before', 90, 0);
    IF NOT EXISTS (SELECT 1 FROM dbo.ReminderFrequencies WHERE DaysBefore = 15) INSERT dbo.ReminderFrequencies (FrequencyName, DaysBefore, DisplayOrder) VALUES (N'15 days before', 15, 5);
    IF NOT EXISTS (SELECT 1 FROM dbo.ReminderFrequencies WHERE DaysBefore = 7)  INSERT dbo.ReminderFrequencies (FrequencyName, DaysBefore, DisplayOrder) VALUES (N'7 days before', 7, 6);
END
GO

/* one row per project that is waiting for its tracker dates; Recipients = the e-mail addresses of the staff assigned to its tasks */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_MissingTrackerDates
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.ProjectId AS projectId, p.ProjectCode AS projectCode, c.CustomerName AS customerName, p.TrackerId AS trackerId,
           (SELECT COUNT(*) FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = p.TrackerId AND (s.IssueDate IS NULL OR s.DueDate IS NULL)) AS missingEntries,
           CONVERT(VARCHAR(10), d.LastDone, 23) AS tasksDoneOn,
           DATEDIFF(DAY, d.LastDone, GETDATE()) AS daysWaiting,
           STUFF((SELECT DISTINCT N';' + e.Email
                  FROM dbo.ProjectTasks k INNER JOIN dbo.Employees e ON e.EmployeeId = k.AssignedEmployeeId
                  WHERE k.ProjectId = p.ProjectId AND e.IsActive = 1 AND NULLIF(LTRIM(RTRIM(e.Email)), N'') IS NOT NULL
                  FOR XML PATH(N'')), 1, 1, N'') AS recipients
    FROM dbo.Projects p
    INNER JOIN dbo.Customers c ON c.CustomerId = p.CustomerId
    CROSS APPLY (SELECT MAX(k.CompletedDate) AS LastDone FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId) d
    WHERE p.Status <> N'Completed' AND p.TrackerId IS NOT NULL
      AND EXISTS (SELECT 1 FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId)
      AND NOT EXISTS (SELECT 1 FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId AND k.Status <> N'Completed')
      AND EXISTS (SELECT 1 FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = p.TrackerId AND (s.IssueDate IS NULL OR s.DueDate IS NULL))
    ORDER BY d.LastDone;
END
GO
PRINT 'Reminder steps and missing-dates query installed.';
GO
