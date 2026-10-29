#define AppName "EVERDUSK"
#define AppNameLower "everdusk"
#define AppExeName "EVERDUSK.exe"
#define AppPublisher "SOBMAN"
#define AppPublisherURL "https://sobman.com/"
#define AppVersion "0.1.0"
#define AppFileVersion "0.1.0.0"
#define AppCopyright "Copyright (C) 2026 SOBMAN"

#define ToolsDir AddBackslash(SourcePath) + "..\tools"
; Create AppIconBig.png and AppIconSmall.png.
#if Exec(ToolsDir+"\resvg.exe", "-w 459 -h 459 data\Common\AppIcon.svg dist\installer\AppIconBig.png", AddBackslash(SourcePath) + "..", 1, SW_SHOWNORMAL) != 0
    #error "Failed to rasterize AppIconBig.png"
#endif
#if Exec(ToolsDir+"\resvg.exe", "-w 147 -h 147 data\Common\AppIcon.svg dist\installer\AppIconSmall.png", AddBackslash(SourcePath) + "..", 1, SW_SHOWNORMAL) != 0
    #error "Failed to rasterize AppIconSmall.png"
#endif
; Convert AppIconBig.bmp and AppIconSmall.bmp.
#if Exec("ffmpeg.exe", "-hide_banner -loglevel error -y -i dist\installer\AppIconBig.png -vf scale=202:202 -pix_fmt bgr24 dist\installer\AppIconBig.bmp", AddBackslash(SourcePath) + "..", 1, SW_SHOWNORMAL) != 0
    #error "Failed to convert AppIconBig.bmp"
#endif
#if Exec("ffmpeg.exe", "-hide_banner -loglevel error -y -i dist\installer\AppIconSmall.png -vf scale=58:58 -pix_fmt bgr24 dist\installer\AppIconSmall.bmp", AddBackslash(SourcePath) + "..", 1, SW_SHOWNORMAL) != 0
    #error "Failed to convert AppIconSmall.bmp"
#endif
; Build and stage the release before packaging it.
#if Exec("pwsh.exe", "-NoProfile -ExecutionPolicy Bypass -File .\build.ps1 -Mode:Production -Vet -Stage", AddBackslash(SourcePath) + "..", 1, SW_SHOWNORMAL) != 0
    #error "Production build failed. Installer compilation aborted."
#endif

[Setup]
; WARNING: Keep this GUID unchanged between releases.
AppId={{F2C2B855-24B8-46EA-BDF1-5D7C5C4D01E6}

AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}

AppPublisher={#AppPublisher}
AppPublisherURL={#AppPublisherURL}
AppSupportURL={#AppPublisherURL}
AppUpdatesURL={#AppPublisherURL}

AppCopyright={#AppCopyright}
LicenseFile=../EULA.txt

UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExeName}

; User-specific installation.
PrivilegesRequired=lowest
DefaultDirName={autopf}\{#AppPublisher}\{#AppName}

DefaultGroupName={#AppPublisher}
DisableProgramGroupPage=yes
UsePreviousGroup=no

DisableWelcomePage=no

; Preserve the user's existing install location and task choices.
UsePreviousAppDir=yes
UsePreviousTasks=yes

; Restrict installation to Windows 10 and later.
; Increase this minimum if the application requires a newer Windows build.
MinVersion=10.0

; 64-bit Windows build.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

SetupIconFile=..\data\Generated\AppIcon.ico
WizardImageFile=..\dist\installer\AppIconBig.bmp
WizardImageFileDynamicDark=..\dist\installer\AppIconBig.bmp
WizardSmallImageFile=..\dist\installer\AppIconSmall.bmp
WizardSmallImageFileDynamicDark=..\dist\installer\AppIconSmall.bmp
WizardImageStretch=no
WizardImageOpacity=255
WizardImageAlphaFormat=none

OutputDir=..\dist\installer
OutputBaseFilename={#AppNameLower}-setup-{#AppVersion}

Compression=lzma2
SolidCompression=yes
WizardStyle=modern dynamic

; Let Setup detect applications holding files that need updating.
CloseApplications=yes
RestartApplications=no

; Windows Explorer metadata for the installer itself.
VersionInfoCompany={#AppPublisher}
VersionInfoDescription={#AppName} Setup
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppFileVersion}
VersionInfoVersion={#AppFileVersion}
VersionInfoCopyright={#AppCopyright}

[Files]
; Stage should contain only runtime files required for this release.
Source: "..\dist\build\stage\*"; \
    DestDir: "{app}"; \
    Excludes: ".stage-stamp,*.pdb,*.ilk,FastNoiseD.dll,*.exp"; \
    Flags: ignoreversion recursesubdirs createallsubdirs

[Tasks]
Name: "desktopicon"; \
    Description: "Create a desktop shortcut"; \
    GroupDescription: "Additional shortcuts:"; \
    Flags: unchecked

[Icons]
; Start Menu/Run
Name: "{group}\{#AppName}"; \
    Filename: "{app}\{#AppExeName}"; \
    WorkingDir: "{app}"

; Start Menu/Uninstall
Name: "{group}\Uninstall {#AppName}"; \
    Filename: "{uninstallexe}"

; Optional desktop shortcut.
Name: "{autodesktop}\{#AppName}"; \
    Filename: "{app}\{#AppExeName}"; \
    WorkingDir: "{app}"; \
    Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; \
    Description: "Launch {#AppName}"; \
    WorkingDir: "{app}"; \
    Flags: postinstall nowait skipifsilent runasoriginaluser
