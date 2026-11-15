<#
.SYNOPSIS
    Transfer Mass Effect Legendary Edition saves between Gaming PC and Steam Deck.

.DESCRIPTION
    Uses SSH/SCP (built into Windows 10/11) over Wi-Fi.
    Before overwriting anything, it backs up the destination's current saves
    to a timestamped subfolder so you can roll back if something goes wrong.

    First time? Choose option [S] from the main menu — it walks you through
    everything you need to do on the Steam Deck before your first transfer.

.PARAMETER SteamDeckIP
    IP address of the Steam Deck on your Wi-Fi (e.g. 192.168.1.42).
    If omitted, the script will prompt you.

.PARAMETER SteamDeckUser
    Linux username on the Steam Deck. Default: deck (correct for all stock Decks).

.EXAMPLE
    .\transfer-me-saves.ps1
    .\transfer-me-saves.ps1 -SteamDeckIP 192.168.1.42
#>

param(
    [string]$SteamDeckIP   = "",
    [string]$SteamDeckUser = "deck"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Save file locations ────────────────────────────────────────────────────────
# Windows: %USERPROFILE%\Documents\BioWare\Mass Effect Legendary Edition\Save
$PC_SAVE_DIR = Join-Path $env:USERPROFILE `
    "Documents\BioWare\Mass Effect Legendary Edition\Save"

# Steam Deck: Proton/WINE prefix for ME:LE (Steam AppID 1328670)
# The game sees this path as C:\Users\steamuser\Documents\...
$DECK_SAVE_DIR = "/home/${SteamDeckUser}/.local/share/Steam/steamapps/compatdata/1328670" +
                 "/pfx/drive_c/users/steamuser/Documents/BioWare" +
                 "/Mass Effect Legendary Edition/Save"
# ──────────────────────────────────────────────────────────────────────────────

function Show-Banner {
    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host "   Mass Effect LE  |  Save Transfer Tool    " -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""
}

function Show-SetupGuide {
    Write-Host ""
    Write-Host "┌──────────────────────────────────────────────────────────────────┐" -ForegroundColor Yellow
    Write-Host "│  ONE-TIME SETUP GUIDE                                            │" -ForegroundColor Yellow
    Write-Host "└──────────────────────────────────────────────────────────────────┘" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "STEP 1 — On this Windows PC: verify OpenSSH Client is installed" -ForegroundColor Cyan
    Write-Host "  Open PowerShell and run:" -ForegroundColor White
    Write-Host "    Get-WindowsCapability -Online | Where-Object Name -like 'OpenSSH.Client*'" -ForegroundColor DarkGray
    Write-Host "  If State is 'NotPresent', install it:" -ForegroundColor White
    Write-Host "    Settings > Apps > Optional Features > Add a feature > OpenSSH Client" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "STEP 2 — On the Steam Deck: set a password" -ForegroundColor Cyan
    Write-Host "  1. Press the STEAM button > Power > Switch to Desktop Mode" -ForegroundColor White
    Write-Host "  2. Open 'Konsole' (the terminal app — find it in the taskbar or app menu)" -ForegroundColor White
    Write-Host "  3. Run this command and follow the prompts:" -ForegroundColor White
    Write-Host "       passwd" -ForegroundColor DarkGray
    Write-Host "  (Pick something you'll remember — you'll type it each time you transfer)" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "STEP 3 — On the Steam Deck: start SSH" -ForegroundColor Cyan
    Write-Host "  You have two options:" -ForegroundColor White
    Write-Host ""
    Write-Host "  Option A — Temporary (RECOMMENDED, more secure):" -ForegroundColor Green
    Write-Host "    Run this in Konsole each time before transferring:" -ForegroundColor White
    Write-Host "      sudo systemctl start sshd" -ForegroundColor DarkGray
    Write-Host "    SSH stops automatically when you reboot the Deck." -ForegroundColor DarkGray
    Write-Host "    Safe to use on hotel/public Wi-Fi — no persistent listener." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  Option B — Permanent (convenient but slightly less secure):" -ForegroundColor DarkYellow
    Write-Host "    Run this once in Konsole:" -ForegroundColor White
    Write-Host "      sudo systemctl enable --now sshd" -ForegroundColor DarkGray
    Write-Host "    SSH starts automatically on every boot." -ForegroundColor DarkGray
    Write-Host "    Fine on your home Wi-Fi (your router blocks it from the internet)." -ForegroundColor DarkGray
    Write-Host "    Avoid using on public/hotel Wi-Fi without disabling SSH first:" -ForegroundColor DarkGray
    Write-Host "      sudo systemctl stop sshd" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "STEP 4 — Find the Steam Deck's IP address" -ForegroundColor Cyan
    Write-Host "  In Konsole, run:" -ForegroundColor White
    Write-Host "    hostname -I" -ForegroundColor DarkGray
    Write-Host "  Note the IP shown (e.g. 192.168.1.42) — you'll enter it when transferring." -ForegroundColor DarkGray
    Write-Host "  Make sure both the PC and Deck are on the same Wi-Fi network." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "STEP 5 — Launch Mass Effect Legendary Edition on both devices at least once" -ForegroundColor Cyan
    Write-Host "  This creates the save directories so the script has somewhere to copy to/from." -ForegroundColor White
    Write-Host ""
    Write-Host "That's it! Run this script again and choose option 1 or 2 to transfer." -ForegroundColor Green
    Write-Host ""
}

function Assert-SSHAvailable {
    foreach ($cmd in "ssh", "scp") {
        if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
            Write-Host "ERROR: '$cmd' not found." -ForegroundColor Red
            Write-Host "Install OpenSSH Client:" -ForegroundColor Yellow
            Write-Host "  Settings > Apps > Optional Features > Add > OpenSSH Client" -ForegroundColor White
            exit 1
        }
    }
}

function Get-Timestamp { Get-Date -Format "yyyy-MM-dd_HH-mm-ss" }

# Run a command on the Steam Deck over SSH.
# $Cmd is passed as a single shell command string to the remote bash.
function Invoke-DeckSSH ([string]$Remote, [string]$Cmd) {
    # Base64-encode the command so quotes/spaces in paths survive the SSH argument boundary.
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Cmd))
    $out = & ssh -o StrictHostKeyChecking=accept-new `
                 -o ConnectTimeout=15 `
                 $Remote `
                 "echo $encoded | base64 -d | bash"
    if ($LASTEXITCODE -ne 0) { throw "SSH command failed (exit $LASTEXITCODE)" }
    return $out
}

function Invoke-DeckSCP ([string[]]$ScpArgs) {
    & scp -o StrictHostKeyChecking=accept-new @ScpArgs
    if ($LASTEXITCODE -ne 0) { throw "SCP failed (exit $LASTEXITCODE)" }
}

# ── Main ───────────────────────────────────────────────────────────────────────
Show-Banner
Assert-SSHAvailable

# Top-level menu — shown before asking for IP so Setup works without a connection
Write-Host "What would you like to do?" -ForegroundColor Yellow
Write-Host "  [S]  Setup guide  (first time? start here)" -ForegroundColor White
Write-Host "  [1]  Gaming PC   -->  Steam Deck  (push your latest PC progress)" -ForegroundColor White
Write-Host "  [2]  Steam Deck  -->  Gaming PC   (pull your latest Deck progress)" -ForegroundColor White
Write-Host ""
$topChoice = (Read-Host "Choice (S / 1 / 2)").Trim().ToUpper()

if ($topChoice -eq "S") {
    Show-SetupGuide
    Write-Host "Press any key to exit..."
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    exit 0
}

$direction = switch ($topChoice) {
    "1" { "pc_to_deck" }
    "2" { "deck_to_pc" }
    default { Write-Host "Invalid choice. Exiting." -ForegroundColor Red; exit 1 }
}
$fromLabel = if ($direction -eq "pc_to_deck") { "Gaming PC"  } else { "Steam Deck" }
$toLabel   = if ($direction -eq "pc_to_deck") { "Steam Deck" } else { "Gaming PC"  }

# Get Steam Deck IP (only needed for an actual transfer)
if (-not $SteamDeckIP) {
    Write-Host ""
    Write-Host "Enter your Steam Deck's IP address." -ForegroundColor Yellow
    Write-Host "(On the Deck, open Konsole and run: hostname -I)" -ForegroundColor DarkGray
    $SteamDeckIP = (Read-Host "Steam Deck IP").Trim()
    if (-not $SteamDeckIP) { Write-Host "No IP provided. Exiting."; exit 1 }
}

$remote = "${SteamDeckUser}@${SteamDeckIP}"

# Confirm before connecting to anything
Write-Host ""
Write-Host "I am copying from $fromLabel to ${toLabel}, are you sure?" -ForegroundColor Yellow
$confirm = (Read-Host "[y/n]").Trim().ToLower()
if ($confirm -ne "y") {
    Write-Host "Cancelled." -ForegroundColor DarkYellow
    exit 0
}

# Test SSH connection
Write-Host ""
Write-Host "Connecting to Steam Deck at ${SteamDeckIP}..." -ForegroundColor Cyan
try {
    $ping = Invoke-DeckSSH -Remote $remote -Cmd "echo connected"
    if ($ping.Trim() -ne "connected") { throw "Unexpected response: $ping" }
    Write-Host "  Connected successfully." -ForegroundColor Green
} catch {
    Write-Host ""
    Write-Host "ERROR: Cannot connect to the Steam Deck." -ForegroundColor Red
    Write-Host "  $_" -ForegroundColor Red
    Write-Host ""
    Write-Host "Troubleshooting:" -ForegroundColor Yellow
    Write-Host "  - Is SSH running on the Deck?  sudo systemctl start sshd" -ForegroundColor White
    Write-Host "  - Correct IP?                  hostname -I   (run on Deck)" -ForegroundColor White
    Write-Host "  - Same Wi-Fi network on both devices?" -ForegroundColor White
    Write-Host "  - Test manually:               ssh $remote" -ForegroundColor White
    exit 1
}

$ts = Get-Timestamp

try {

    # ── PC -> Steam Deck ─────────────────────────────────────────────────────
    if ($direction -eq "pc_to_deck") {

        # Step 0: pre-flight — verify source exists, ensure destination exists
        Write-Host ""
        Write-Host "[0/2] Checking directories..." -ForegroundColor Cyan
        if (-not (Test-Path $PC_SAVE_DIR)) {
            throw "PC save directory not found: $PC_SAVE_DIR`nLaunch ME:LE on the PC at least once to create it, then try again."
        }
        Write-Host "  PC source:  $PC_SAVE_DIR" -ForegroundColor DarkGray
        $deckDestExists = (Invoke-DeckSSH -Remote $remote `
            -Cmd "[ -d '$DECK_SAVE_DIR' ] && echo yes || echo no").Trim()
        if ($deckDestExists -ne "yes") {
            throw "Steam Deck save directory not found: $DECK_SAVE_DIR`nLaunch ME:LE on the Deck and save at least once, then try again."
        }
        Write-Host "  Deck dest:  $DECK_SAVE_DIR" -ForegroundColor DarkGray

        # Step 1: backup existing Deck saves
        Write-Host "[1/2] Backing up Steam Deck saves..." -ForegroundColor Cyan
        $deckBackupDir = "${DECK_SAVE_DIR}/__backups/${ts}"
        $backupCmd = @"
if [ "\$(ls -A '$DECK_SAVE_DIR' 2>/dev/null | grep -v '^__backups$')" ]; then
  mkdir -p '$deckBackupDir'
  find '$DECK_SAVE_DIR' -maxdepth 1 -mindepth 1 -not -name '__backups' \
    -exec cp -r {} '$deckBackupDir/' \;
  echo "Backed up to: $deckBackupDir"
else
  echo "No existing saves on Deck — skipping backup."
fi
"@
        Invoke-DeckSSH -Remote $remote -Cmd $backupCmd |
            ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }

        # Step 2: upload PC saves to Deck
        Write-Host "[2/2] Uploading PC saves to Steam Deck..." -ForegroundColor Cyan
        $items = @(Get-ChildItem $PC_SAVE_DIR -Exclude "__backups")
        if (-not $items) { throw "No save files found in: $PC_SAVE_DIR" }

        foreach ($item in $items) {
            Write-Host "  -> $($item.Name)" -ForegroundColor DarkGray
            Invoke-DeckSCP @("-r", $item.FullName, "${remote}:'${DECK_SAVE_DIR}/'")
        }

        Write-Host ""
        Write-Host "Done! PC saves are now on your Steam Deck." -ForegroundColor Green
        Write-Host "  Deck backup: ${DECK_SAVE_DIR}/__backups/${ts}" -ForegroundColor DarkGray

    # ── Steam Deck -> PC ─────────────────────────────────────────────────────
    } else {

        # Step 0: pre-flight — verify source exists, ensure destination exists
        Write-Host ""
        Write-Host "[0/2] Checking directories..." -ForegroundColor Cyan
        $deckDirExists = (Invoke-DeckSSH -Remote $remote `
            -Cmd "[ -d '$DECK_SAVE_DIR' ] && echo yes || echo no").Trim()
        if ($deckDirExists -ne "yes") {
            throw "Steam Deck save directory not found: $DECK_SAVE_DIR`nLaunch ME:LE on the Deck at least once to create it, then try again."
        }
        Write-Host "  Deck source: $DECK_SAVE_DIR" -ForegroundColor DarkGray
        if (-not (Test-Path $PC_SAVE_DIR)) {
            throw "PC save directory not found: $PC_SAVE_DIR`nLaunch ME:LE on the PC and save at least once, then try again."
        }
        Write-Host "  PC dest:     $PC_SAVE_DIR" -ForegroundColor DarkGray

        # Step 1: backup existing PC saves
        Write-Host "[1/2] Backing up PC saves..." -ForegroundColor Cyan
        $existingItems = @(Get-ChildItem $PC_SAVE_DIR -Exclude "__backups")
        if ($existingItems) {
            $pcBackupDir = Join-Path $PC_SAVE_DIR "__backups\$ts"
            New-Item -ItemType Directory -Force -Path $pcBackupDir | Out-Null
            foreach ($item in $existingItems) {
                Copy-Item $item.FullName -Destination $pcBackupDir -Recurse -Force
                Write-Host "  $($item.Name)" -ForegroundColor DarkGray
            }
            Write-Host "  Backed up to: $pcBackupDir" -ForegroundColor DarkGray
        } else {
            Write-Host "  No existing PC saves — skipping backup." -ForegroundColor DarkGray
        }

        # Step 2: download Deck saves to PC
        Write-Host "[2/2] Downloading Steam Deck saves to PC..." -ForegroundColor Cyan
        $rawList = Invoke-DeckSSH -Remote $remote `
            -Cmd "ls -1 '$DECK_SAVE_DIR' | grep -v '^__backups$'"
        $deckItems = @($rawList -split "`n" |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -ne "" })

        if (-not $deckItems) {
            throw "No save files found in: $DECK_SAVE_DIR"
        }

        foreach ($item in $deckItems) {
            Write-Host "  <- $item" -ForegroundColor DarkGray
            Invoke-DeckSCP @("-r", "${remote}:'${DECK_SAVE_DIR}/${item}'", "${PC_SAVE_DIR}\")
        }

        Write-Host ""
        Write-Host "Done! Steam Deck saves are now on your PC." -ForegroundColor Green
        if (Test-Path (Join-Path $PC_SAVE_DIR "__backups\$ts")) {
            Write-Host "  PC backup: $(Join-Path $PC_SAVE_DIR "__backups\$ts")" -ForegroundColor DarkGray
        }
    }

} catch {
    Write-Host ""
    Write-Host "ERROR: $_" -ForegroundColor Red
    Write-Host ""
    Write-Host "Troubleshooting:" -ForegroundColor Yellow
    Write-Host "  Manually test SSH:   ssh $remote" -ForegroundColor White
    Write-Host "  List Deck saves:     ssh $remote `"ls '$DECK_SAVE_DIR'`"" -ForegroundColor White
    Write-Host "  Check PC saves:      $PC_SAVE_DIR" -ForegroundColor White
    exit 1
}

Write-Host ""
Write-Host "Press any key to exit..."
$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
