; ============================================================================
; SEAS OMR — Commercial Windows x64 Installer (Inno Setup 6)
; Guarantees clean In-Place Upgrades via a permanent fixed AppId GUID
; (NEVER creates duplicate side-by-side installations!).
; ============================================================================

#ifndef MyAppVersion
  #define MyAppVersion "4.0.0.1"
#endif
#ifndef MyReleaseDir
  #define MyReleaseDir "..\..\mobile\build\windows\x64\runner\Release"
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\..\mobile\build\windows\installer"
#endif

[Setup]
; Permanent GUID — DO NOT CHANGE across future versions so Windows always upgrades in-place!
AppId={{7E8A4F2C-5B19-4C84-9D31-8C4E12B7A901}
AppName=SEAS OMR
AppVersion={#MyAppVersion}
AppVerName=SEAS OMR {#MyAppVersion}
AppPublisher=SEAS OMR — Smart Examination & Assessment System
AppSupportURL=https://github.com/Aladeeb12/SEAS
DefaultDirName={autopf}\SEAS OMR
DefaultGroupName=SEAS OMR
UsePreviousAppDir=yes
UsePreviousGroup=yes
DisableProgramGroupPage=yes
; Allows per-user or all-users installation without blocking standard school PCs
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Cleanly closes a running SEAS OMR instance before replacing binaries
CloseApplications=force
CloseApplicationsFilter=seas_mobile.exe
RestartApplications=no
OutputDir={#MyOutputDir}
OutputBaseFilename=SEAS_OMR_Setup
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\seas_mobile.exe

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#MyReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\SEAS OMR"; Filename: "{app}\seas_mobile.exe"
Name: "{autodesktop}\SEAS OMR"; Filename: "{app}\seas_mobile.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\seas_mobile.exe"; Description: "{cm:LaunchProgram,SEAS OMR}"; Flags: nowait postinstall skipifsilent
