<#
.SYNOPSIS
    PVS-RADAR: Provisioning Services Replication Analysis & Disk Assessment Reporter
    
.DESCRIPTION
    PVS-RADAR is a comprehensive monitoring and analysis tool for Citrix Provisioning Services (PVS) 
    environments. It performs deep analysis of vDisk replication status at the version level, 
    evaluates load balancing configurations, and provides detailed reporting through multiple output formats.

    Key Capabilities:
    - Version-level replication analysis (checks each vDisk version individually)
    - Active version monitoring (only analyzes production/test versions, ignores maintenance mode)
    - Load balancing readiness assessment
    - High availability risk identification
    - Multi-format reporting (Console, JSON, EventLog, Daily Logs)
    - Customizable monitoring thresholds
    - Enterprise monitoring system integration

.PARAMETER PvsServer
    The Citrix PVS server to connect to for monitoring operations.
    
.PARAMETER SiteName
    The PVS site name to monitor. Must match the exact site name in your PVS farm.
    
.PARAMETER MinimumServers
    Minimum number of servers required for a vDisk version to be considered "safely replicated".
    Default: 2 servers. Adjust based on your high availability requirements.
    
.PARAMETER MinConnections
    Minimum number of active device connections required for a vDisk to be included in analysis.
    Default: 0 (includes all vDisks). Set higher to focus on heavily-used vDisks.
    
.PARAMETER ShowDetails
    Enables detailed output showing version-level replication information for each vDisk.
    Useful for troubleshooting and detailed analysis.
    
.PARAMETER WriteToEventLog
    Creates Windows Application EventLog entries for each insufficiently replicated vDisk version.
    Requires local administrator rights for initial EventLog source registration.
    
.PARAMETER OutputJson
    Full file path for structured JSON report output. Creates directories if they don't exist.
    Overwrites existing files. Useful for automated reporting and monitoring integration.
    
.PARAMETER LogPath
    Directory path for daily log files. Default: $env:TEMP
    Log files use format: PVS-RADAR-YYYY-MM-DD.log and append if run multiple times per day.
    
.PARAMETER Username
    Username for PVS connection (optional). If not provided, uses current user credentials.
    
.PARAMETER Domain
    Domain for PVS connection (optional). Required if Username is from different domain.
    
.PARAMETER Password
    Password for PVS connection (optional). Required if Username is provided.

.EXAMPLE
    .\PVS-RADAR.ps1 -PvsServer "PVS01" -SiteName "Production"
    
    Basic monitoring of the Production site via PVS01 server using current credentials.

.EXAMPLE
    .\PVS-RADAR.ps1 -PvsServer "PVS01" -SiteName "Production" -ShowDetails -MinimumServers 3
    
    Detailed monitoring requiring 3+ servers for safe replication, showing version-level details.

.EXAMPLE
    .\PVS-RADAR.ps1 -PvsServer "PVS01" -SiteName "Production" -WriteToEventLog -OutputJson "C:\Reports\PVS-Status.json"
    
    Full monitoring with EventLog integration and JSON report export.

.EXAMPLE
    .\PVS-RADAR.ps1 -PvsServer "PVS01" -SiteName "Production" -MinConnections 10 -LogPath "C:\Logs\PVS"
    
    Monitor only vDisks with 10+ active connections, using custom log directory.

.NOTES
    File Name      : PVS-RADAR.ps1
    Version        : 1.1
    Author         : Mathias Kowalkowski <mathias.kowalkowski@sva.de>
    Prerequisite   : Citrix PVS Console must be installed
    Copyright      : (c) 2025. All rights reserved.
    
    Change Log:
    v1.1 - Version-level replication monitoring, JSON output, EventLog integration
    v1.0 - Initial release with basic vDisk monitoring

.LINK
    https://github.com/MathiasK-SVA/pvs-radar
    
.INPUTS
    None. You cannot pipe objects to PVS-RADAR.
    
.OUTPUTS
    System.String. Console output with monitoring results.
    System.IO.FileInfo. JSON report file (if -OutputJson specified).
    System.Diagnostics.EventLogEntry. EventLog entries (if -WriteToEventLog specified).
    System.IO.FileInfo. Daily log file in specified LogPath.
#>

param (
    [Parameter(Mandatory = $true)]
    [string]$PvsServer,

    [Parameter(Mandatory = $true)]
    [string]$SiteName,

    [Parameter(Mandatory = $false)]
    [int]$MinimumServers = 2,

    [Parameter(Mandatory = $false)]
    [int]$MinConnections = 0,

    [Parameter(Mandatory = $false)]
    [switch]$ShowDetails,

    [Parameter(Mandatory = $false)]
    [switch]$WriteToEventLog,

    [Parameter(Mandatory = $false)]
    [string]$OutputJson,

    [Parameter(Mandatory = $false)]
    [string]$LogPath = $env:TEMP,

    [Parameter(Mandatory = $false)]
    [string]$Username,

    [Parameter(Mandatory = $false)]
    [string]$Domain,

    [Parameter(Mandatory = $false)]
    [string]$Password
)

# Function to write to log file
function Write-LogMessage {
    param (
        [string]$Message,
        [string]$LogPath,
        [string]$Level = "INFO"
    )
    
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logDate = Get-Date -Format "yyyy-MM-dd"
    $logFileName = "PVS-RADAR-$logDate.log"
    $fullLogPath = Join-Path $LogPath $logFileName
    
    # Ensure log directory exists
    if (-not (Test-Path $LogPath)) {
        New-Item -Path $LogPath -ItemType Directory -Force | Out-Null
    }
    
    $logEntry = "[$timestamp] [$Level] $Message"
    Add-Content -Path $fullLogPath -Value $logEntry
}

# Function to initialize EventLog source
function Initialize-EventLogSource {
    param (
        [string]$SourceName = "PVS-RADAR",
        [string]$LogName = "Application"
    )
    
    try {
        if (-not [System.Diagnostics.EventLog]::SourceExists($SourceName)) {
            Write-Verbose "Registering Event Log source '$SourceName' in log '$LogName'..."
            New-EventLog -LogName $LogName -Source $SourceName
            Write-LogMessage -Message "Event Log source '$SourceName' registered successfully" -LogPath $LogPath
        }
        return $true
    } catch {
        Write-Warning "Failed to register Event Log source '$SourceName': $_"
        Write-LogMessage -Message "Failed to register Event Log source '$SourceName': $_" -LogPath $LogPath -Level "ERROR"
        return $false
    }
}

# Function to write EventLog entry for replication issues
function Write-ReplicationEventLog {
    param (
        [string]$VDiskName,
        [string]$Version,
        [string[]]$MissingServers,
        [string]$SourceName = "PVS-RADAR",
        [int]$EventId = 2001
    )
    
    $message = @"
PVS-RADAR: vDisk Replication Issue Detected

vDisk Name: $VDiskName
Version: $Version
Missing from servers: $($MissingServers -join ', ')

This vDisk version is not sufficiently replicated across the PVS farm. 
Consider replicating this version to ensure high availability.

Farm Details:
- Site: $SiteName
- Minimum required servers: $MinimumServers
- Current replication count: $($servers.Count - $MissingServers.Count)/$($servers.Count)

Generated by PVS-RADAR (Provisioning Services Replication Analysis & Disk Assessment Reporter)
"@

    try {
        Write-EventLog -LogName "Application" -Source $SourceName -EntryType "Warning" -EventId $EventId -Message $message
        Write-LogMessage -Message "EventLog entry created for vDisk '$VDiskName' version '$Version'" -LogPath $LogPath
    } catch {
        Write-Warning "Failed to write EventLog entry for vDisk '$VDiskName': $_"
        Write-LogMessage -Message "Failed to write EventLog entry for vDisk '$VDiskName': $_" -LogPath $LogPath -Level "ERROR"
    }
}
# Function to load PVS PowerShell Snap-In / Module
function Initialize-PvsSnapIn {
    Write-Verbose "Loading Citrix PVS PowerShell module…" 

	$dllPath = "$env:ProgramFiles\Citrix\Provisioning Services Console\Citrix.PVS.SnapIn.dll"
	if (-not (Test-Path $dllPath)) {
		Write-Verbose "ERROR: Did not find PVS Snap-In DLL at: $dllPath" 
		Write-Verbose "Please ensure Citrix PVS Console is installed"
		return $false
	}

	try {
		Import-Module -Name $dllPath -ErrorAction Stop
		Write-Verbose "PVS Snap-In loaded successfully from DLL"
		return $true
	} catch {
		Write-Verbose "ERROR: Failed to import PVS Snap-In from DLL: $_"
		Write-Verbose "Consider registering the Snap-In using:"
		Write-Verbose "  %systemroot%\Microsoft.NET\Framework64\v4.0.30319\installutil.exe `"$dllPath`""
		Write-Verbose "Then restart PowerShell and try again."
		return $false
	}
}

# Function to establish PVS connection
function Connect-PvsServer {
    param (
        [string]$ServerName,
        [string]$Username = "",
        [string]$Domain = "",
        [string]$Password = ""
    )

    try {
        if ($Username -and $Password) {
            if ($Domain) {
                Set-PvsConnection -Server $ServerName -User $Username -Domain $Domain -Password $Password
            } else {
                Set-PvsConnection -Server $ServerName -User $Username -Password $Password
            }
            Write-Verbose "Connected to PVS server '$ServerName' with credentials"
        } else {
            Set-PvsConnection -Server $ServerName
            Write-Verbose "Connected to PVS server '$ServerName' using current credentials"
        }

        # Verify connection
        $connection = Get-PvsConnection
        if ($connection) {
            Write-Verbose "Connection verified: $($connection.Server):$($connection.Port)"
            return $true
        } else {
            Write-Verbose "Failed to verify PVS connection"
            return $false
        }
    } catch {
        Write-Verbose "Failed to connect to PVS server '$ServerName': $_"
        return $false
    }
}

# Improved function to check vDisk replication status per version
function Test-VDiskReplicationPerVersion {
    param (
        [Parameter(Mandatory = $true)]
        [PSObject]$VDisk,
        [Parameter(Mandatory = $true)]
        [PSObject[]]$Servers,
        [Parameter(Mandatory = $true)]
        [int]$MinServers
    )

    # Get all versions of this vDisk that are in production/test mode (Access=0)
    try {
        $allVersions = Get-PvsDiskVersion -Name $VDisk.Name -SiteName $VDisk.SiteName -StoreName $VDisk.StoreName
        $activeVersions = $allVersions | Where-Object { $_.Access -eq 0 }
        
        if (-not $activeVersions) {
            Write-Verbose "No active versions (Access=0) found for vDisk '$($VDisk.Name)'"
            return @{
                AllVersionsReplicated     = $false
                VersionResults            = @()
                TotalDeviceCount          = 0
                OverallReplicationStatus  = "No active versions"
                ProblematicVersions       = @()
            }
        }
    } catch {
        Write-Warning "Unable to retrieve versions for vDisk '$($VDisk.Name)': $_"
        return @{
            AllVersionsReplicated     = $false
            VersionResults            = @()
            TotalDeviceCount          = 0
            OverallReplicationStatus  = "Error retrieving versions"
            ProblematicVersions       = @()
        }
    }

    # Get inventory for this vDisk across all servers
    try {
        $inventory = Get-PvsDiskInventory -DiskLocatorId $VDisk.DiskLocatorId
    } catch {
        Write-Warning "Unable to retrieve inventory for vDisk '$($VDisk.Name)': $_"
        return @{
            AllVersionsReplicated     = $false
            VersionResults            = @()
            TotalDeviceCount          = 0
            OverallReplicationStatus  = "Error retrieving inventory"
            ProblematicVersions       = @()
        }
    }

    $versionResults = @()
    $totalDeviceCount = 0
    $allVersionsGood = $true
    $problematicVersions = @()

    # Check each active version
    foreach ($version in $activeVersions) {
        $replicatedServers = @()
        $missingServers = @()
        
        # Check replication status for this specific version across all servers
        foreach ($server in $Servers) {
            $entry = $inventory | Where-Object { 
                $_.ServerName -eq $server.Name -and 
                $_.Version -eq $version.Version 
            }
            
            if ($entry -and $entry.State -eq 0) {
                # State = 0 means the version is up-to-date on this server
                $replicatedServers += $server.Name
            } else {
                # State = 1 or missing entry means not replicated/out-of-sync
                $missingServers += $server.Name
            }
        }

        $repCount = $replicatedServers.Count
        $isSufficient = ($repCount -ge $MinServers)
        
        if (-not $isSufficient) {
            $allVersionsGood = $false
            $problematicVersions += $version.Version
        }

        # Add device count for this version
        $totalDeviceCount += $version.DeviceCount

        $versionResults += [PSCustomObject]@{
            Version                 = $version.Version
            DeviceCount            = $version.DeviceCount
            ReplicatedServers      = $replicatedServers
            MissingServers         = $missingServers
            ReplicationCount       = $repCount
            IsReplicationSufficient = $isSufficient
            Access                 = $version.Access
        }
    }

    # Determine overall status
    $overallStatus = if ($allVersionsGood) {
        "All active versions sufficiently replicated"
    } else {
        "Some versions have insufficient replication"
    }

    return @{
        AllVersionsReplicated     = $allVersionsGood
        VersionResults            = $versionResults
        TotalDeviceCount          = $totalDeviceCount
        OverallReplicationStatus  = $overallStatus
        ProblematicVersions       = $problematicVersions
        ActiveVersionCount        = $activeVersions.Count
    }
}

# Initialize logging and EventLog
Write-LogMessage -Message "PVS-RADAR started - Server: $PvsServer, Site: $SiteName" -LogPath $LogPath

# Initialize EventLog source if WriteToEventLog is enabled
if ($WriteToEventLog) {
    $eventLogInitialized = Initialize-EventLogSource
    if (-not $eventLogInitialized) {
        Write-LogMessage -Message "EventLog initialization failed - EventLog entries will be skipped" -LogPath $LogPath -Level "WARN"
    }
}

# Initialize data collection for JSON output
$jsonData = @{
    ScriptInfo = @{
        ScriptName = "PVS-RADAR"
        ScriptFullName = "Provisioning Services Replication Analysis & Disk Assessment Reporter"
        Version = "2.0"
        RunTime = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        PvsServer = $PvsServer
        SiteName = $SiteName
        MinimumServers = $MinimumServers
        MinConnections = $MinConnections
    }
    Servers = @()
    VDisks = @()
    Summary = @{}
}

# Initialize PVS Snap-In
if (-not (Initialize-PvsSnapIn)) {
    Write-Verbose "Cannot proceed without PVS PowerShell module. Exiting." 
    exit 1
}

# Connect to PVS server
if (-not (Connect-PvsServer -ServerName $PvsServer -Username $Username -Domain $Domain -Password $Password)) {
    Write-Verbose "Cannot proceed without PVS connection. Exiting."
    exit 1
}

# Get all servers in the site
try {
    $servers = Get-PvsServer -SiteName $SiteName
    if (-not $servers) {
        Write-Verbose "No servers found in site '$SiteName'" 
        Write-LogMessage -Message "No servers found in site '$SiteName'" -LogPath $LogPath -Level "ERROR"
        exit 1
    }
    Write-Verbose "Found $($servers.Count) servers in site '$SiteName'" 
    Write-LogMessage -Message "Found $($servers.Count) servers in site '$SiteName'" -LogPath $LogPath
    
    # Add servers to JSON data
    $jsonData.Servers = $servers | ForEach-Object {
        @{
            Name = $_.Name
            ServerId = $_.ServerId
            SiteName = $_.SiteName
        }
    }
} catch {
    Write-Verbose "Failed to get servers from site '$SiteName': $_" 
    Write-LogMessage -Message "Failed to get servers from site '$SiteName': $_" -LogPath $LogPath -Level "ERROR"
    exit 1
}

# Get all vDisks (disk locators) in the site
try {
    $allVDisks = Get-PvsDiskLocator -SiteName $SiteName
    if (-not $allVDisks) {
        Write-Verbose "No vDisks found in site '$SiteName'" 
        Write-LogMessage -Message "No vDisks found in site '$SiteName'" -LogPath $LogPath -Level "WARN"
        exit 0
    }
    Write-Verbose "Found $($allVDisks.Count) total vDisks in site '$SiteName'" 
    Write-LogMessage -Message "Found $($allVDisks.Count) total vDisks in site '$SiteName'" -LogPath $LogPath
} catch {
    Write-Verbose "Failed to get vDisks from site '$SiteName': $_" 
    Write-LogMessage -Message "Failed to get vDisks from site '$SiteName': $_" -LogPath $LogPath -Level "ERROR"
    exit 1
}

# Initialize counters and collections
$monitoringResults = [PSCustomObject]@{
    LoadBalancedOK             = 0
    LoadBalancedInsufficient   = 0
    SingleServerOK             = 0
    SingleServerInsufficient   = 0
    VersionIssues              = 0
}
$problemVDisks = @()

# Display operation mode and filtering info
Write-Verbose "`n[PVS-RADAR] Provisioning Services Replication Analysis & Disk Assessment Reporter" 
Write-Verbose "[MODE] Monitoring replication status and load balancing configuration" 
Write-Verbose "[DATA] Filtering: vDisks with $MinConnections+ active connections (across all active versions)"
Write-Verbose "[SYNC] Requirement: All active versions should be on $MinimumServers+ servers for safe load balancing"

# Process each vDisk
foreach ($vDisk in $allVDisks) {
    $vDiskName = $vDisk.Name
    $storeName = $vDisk.StoreName

    # Check replication status per version
    $versionStatus = Test-VDiskReplicationPerVersion -VDisk $vDisk -Servers $servers -MinServers $MinimumServers
    
    # Use total device count across all active versions
    $connectionCount = $versionStatus.TotalDeviceCount

    # Skip if below MinConnections
    if ($connectionCount -lt $MinConnections) {
        continue
    }

    if ($ShowDetails) {
        Write-Verbose "`n[DISK] vDisk: $vDiskName (Total Connections: $connectionCount across $($versionStatus.ActiveVersionCount) active versions)" 
    }

    # Get current load balancing status (ServerName blank => load-balanced)
    try {
        $diskInfo = Get-PvsDiskInfo -Name $vDiskName -SiteName $SiteName -StoreName $storeName -ErrorAction Stop
        $isCurrentlyLoadBalanced = [string]::IsNullOrEmpty($diskInfo.ServerName)
        $currentServer = $diskInfo.ServerName
    } catch {
        Write-Warning "Could not retrieve info for vDisk '$vDiskName': $_"
        Write-LogMessage -Message "Could not retrieve info for vDisk '$vDiskName': $_" -LogPath $LogPath -Level "ERROR"
        $isCurrentlyLoadBalanced = $false
        $currentServer = "Unknown"
    }

    # Determine status based on load balancing and version replication
    $status = ""
    $action = ""
    $issue = $false

    if ($isCurrentlyLoadBalanced) {
        if ($versionStatus.AllVersionsReplicated) {
            $status = "[OK] Load Balanced & All Versions Well Replicated"
            $monitoringResults.LoadBalancedOK++
        } else {
            $status = "[WARN] Load Balanced but Some Versions Have Insufficient Replication"
            $action = "RISK: Versions $($versionStatus.ProblematicVersions -join ', ') not sufficiently replicated"
            $issue = $true
            $monitoringResults.LoadBalancedInsufficient++
            $monitoringResults.VersionIssues++
        }
    } else {
        if ($versionStatus.AllVersionsReplicated) {
            $status = "[READY] Single Server but All Versions Well Replicated"
            $action = "RECOMMENDATION: Could enable load balancing safely"
            $issue = $true
            $monitoringResults.SingleServerOK++
        } else {
            $status = "[PROBLEM] Single Server & Some Versions Have Insufficient Replication"
            $action = "ISSUE: Versions $($versionStatus.ProblematicVersions -join ', ') not sufficiently replicated, assigned to '$currentServer'"
            $issue = $true
            $monitoringResults.SingleServerInsufficient++
            $monitoringResults.VersionIssues++
        }
    }

    # Write EventLog entries for insufficiently replicated versions
    if ($WriteToEventLog -and $eventLogInitialized -and $versionStatus.VersionResults) {
        foreach ($versionResult in $versionStatus.VersionResults) {
            if (-not $versionResult.IsReplicationSufficient -and $versionResult.MissingServers.Count -gt 0) {
                Write-ReplicationEventLog -VDiskName $vDiskName -Version $versionResult.Version -MissingServers $versionResult.MissingServers
            }
        }
    }

    # Collect data for JSON output
    $vDiskData = @{
        Name = $vDiskName
        StoreName = $storeName
        TotalConnections = $connectionCount
        ActiveVersions = $versionStatus.ActiveVersionCount
        IsLoadBalanced = $isCurrentlyLoadBalanced
        CurrentServer = $currentServer
        AllVersionsReplicated = $versionStatus.AllVersionsReplicated
        Status = $status
        Action = $action
        Issue = $issue
        VersionDetails = @()
        ProblematicVersions = $versionStatus.ProblematicVersions
    }

    # Add version details to JSON data
    foreach ($versionResult in $versionStatus.VersionResults) {
        $vDiskData.VersionDetails += @{
            Version = $versionResult.Version
            DeviceCount = $versionResult.DeviceCount
            ReplicationCount = $versionResult.ReplicationCount
            IsReplicationSufficient = $versionResult.IsReplicationSufficient
            ReplicatedServers = $versionResult.ReplicatedServers
            MissingServers = $versionResult.MissingServers
            Access = $versionResult.Access
        }
    }

    $jsonData.VDisks += $vDiskData

    # Show details if requested or if there's an issue
    if ($ShowDetails -or $issue) {
        Write-Verbose "   Status: $status"
        if ($action) { Write-Verbose "   Action: $action" }
        Write-Verbose "   Overall Replication: $($versionStatus.OverallReplicationStatus)"

        if ($ShowDetails -and $versionStatus.VersionResults.Count -gt 0) {
            Write-Verbose "   Version Details:"
            foreach ($versionResult in $versionStatus.VersionResults) {
                $versionStatus_str = if ($versionResult.IsReplicationSufficient) { "OK" } else { "INSUFFICIENT" }
                Write-Verbose "      Version $($versionResult.Version): $($versionResult.ReplicationCount)/$($servers.Count) servers, $($versionResult.DeviceCount) devices [$versionStatus_str]"
                
                if ($ShowDetails -and -not $versionResult.IsReplicationSufficient) {
                    if ($versionResult.ReplicatedServers.Count -gt 0) {
                        Write-Verbose "         Available on: $($versionResult.ReplicatedServers -join ', ')"
                    }
                    if ($versionResult.MissingServers.Count -gt 0) {
                        Write-Verbose "         Missing from: $($versionResult.MissingServers -join ', ')"
                    }
                }
            }
        }
        
        if ($issue) {
            Write-LogMessage -Message "Issue detected - vDisk: $vDiskName, Status: $status" -LogPath $LogPath -Level "WARN"
        }
    }

    # Track problem vDisks for summary table
    if ($issue) {
        $problemVDisks += [PSCustomObject]@{
            Name                    = $vDiskName
            Connections             = $connectionCount
            ActiveVersions          = $versionStatus.ActiveVersionCount
            CurrentServer           = $currentServer
            LoadBalanced            = $isCurrentlyLoadBalanced
            AllVersionsReplicated   = $versionStatus.AllVersionsReplicated
            ProblematicVersions     = $versionStatus.ProblematicVersions -join ', '
            ReadyForLoadBalancing   = ($versionStatus.AllVersionsReplicated -and -not $isCurrentlyLoadBalanced)
            Status                  = $status
            Action                  = $action
        }
    }
}

# Display comprehensive summary
Write-Verbose "[PVS-RADAR] ANALYSIS SUMMARY" 
Write-LogMessage -Message "Analysis completed. Generating summary..." -LogPath $LogPath

$relevantvDisks = 0
foreach ($vDisk in $allVDisks) {
    try {
        $versions = Get-PvsDiskVersion -Name $vDisk.Name -SiteName $vDisk.SiteName -StoreName $vDisk.StoreName
        $activeVersions = $versions | Where-Object { $_.Access -eq 0 }
        $totalConnections = ($activeVersions | Measure-Object -Property DeviceCount -Sum).Sum
        if ($totalConnections -ge $MinConnections) {
            $relevantvDisks++
        }
    } catch {
        # Skip problematic vDisks in count
    }
}

Write-Verbose "Scope: $($allVDisks.Count) total vDisks; $relevantvDisks vDisks with $MinConnections+ connections across active versions"
Write-Verbose "Criteria: All active versions should be on $MinimumServers+ servers for safe load balancing"
Write-Verbose ""

Write-Verbose "Current Status:" 
Write-Verbose "   Load balanced & all versions well replicated: $($monitoringResults.LoadBalancedOK)" 
Write-Verbose "   Load balanced but version replication issues: $($monitoringResults.LoadBalancedInsufficient)" 
Write-Verbose "   Single server but all versions well replicated: $($monitoringResults.SingleServerOK)" 
Write-Verbose "   Single server & version replication issues: $($monitoringResults.SingleServerInsufficient)" 
Write-Verbose "   vDisks with version replication issues: $($monitoringResults.VersionIssues)"

# Add summary to JSON data
$jsonData.Summary = @{
    TotalVDisks = $allVDisks.Count
    RelevantVDisks = $relevantvDisks
    LoadBalancedOK = $monitoringResults.LoadBalancedOK
    LoadBalancedInsufficient = $monitoringResults.LoadBalancedInsufficient
    SingleServerOK = $monitoringResults.SingleServerOK
    SingleServerInsufficient = $monitoringResults.SingleServerInsufficient
    VersionIssues = $monitoringResults.VersionIssues
    ProblemsFound = $problemVDisks.Count
}

Write-LogMessage -Message "Summary: $($allVDisks.Count) total vDisks, $relevantvDisks relevant, $($problemVDisks.Count) with issues" -LogPath $LogPath

# Show problem vDisks summary if any
if ($problemVDisks.Count -gt 0) {
    Write-Verbose ""
    Write-Verbose "VDISKS REQUIRING ATTENTION ($($problemVDisks.Count)):" 
    Write-Verbose ("-" * 50) 

    $problemVDisks | Format-Table -Property Name, Connections, ActiveVersions, LoadBalanced, AllVersionsReplicated, ProblematicVersions, Action -AutoSize -Wrap

    # Actionable recommendations
    $readyForLB      = ($problemVDisks | Where-Object { $_.ReadyForLoadBalancing }).Count
    $needReplication = ($problemVDisks | Where-Object { -not $_.ReadyForLoadBalancing }).Count

    Write-Verbose "[NOTES] RECOMMENDATIONS:" 
    if ($readyForLB -gt 0) {
        Write-Verbose "   $readyForLB vDisks are ready for load balancing (well replicated but locked to single server)"
    }
    if ($needReplication -gt 0) {
        Write-Verbose "   $needReplication vDisks need version replication to more servers first"
    }
    if ($monitoringResults.LoadBalancedInsufficient -gt 0) {
        Write-Verbose "   $($monitoringResults.LoadBalancedInsufficient) load-balanced vDisks have version replication risks"
    }
    if ($monitoringResults.VersionIssues -gt 0) {
        Write-Verbose "   Review specific versions that need replication to additional servers"
    }
}

# Output JSON data if requested
if ($OutputJson) {
    try {
        # Ensure the directory exists
        $jsonDir = Split-Path $OutputJson -Parent
        if ($jsonDir -and -not (Test-Path $jsonDir)) {
            New-Item -Path $jsonDir -ItemType Directory -Force | Out-Null
        }
        
        # Convert to JSON and write to file (overwrite if exists)
        $jsonData | ConvertTo-Json -Depth 10 | Out-File -FilePath $OutputJson -Encoding UTF8 -Force
        Write-Verbose "JSON data exported to: $OutputJson"
        Write-LogMessage -Message "JSON data exported to: $OutputJson" -LogPath $LogPath
    } catch {
        Write-Warning "Failed to write JSON output to '$OutputJson': $_"
        Write-LogMessage -Message "Failed to write JSON output to '$OutputJson': $_" -LogPath $LogPath -Level "ERROR"
    }
}

# Final logging
Write-LogMessage -Message "PVS-RADAR analysis completed successfully" -LogPath $LogPath

# Clean up connection
try {
#    Clear-PvsConnection -ErrorAction SilentlyContinue
    Write-LogMessage -Message "PVS-RADAR connection cleanup completed" -LogPath $LogPath
} catch {
    # Ignore cleanup errors
    Write-LogMessage -Message "PVS-RADAR connection cleanup encountered non-critical errors" -LogPath $LogPath -Level "WARN"
}