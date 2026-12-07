; Windows installer (Inno Setup 6). CI usage:
;   iscc /DAppVersion=3.0.0 /DAppArch=x64 /DSourceDir=<absolute Release directory> \
;     /DOutputBaseFilename=<output base name> windows\packaging\installer.iss

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef AppArch
  #define AppArch "x64"
#endif
#define AppUserModelId "FaixaLivre.Player"

[Setup]
AppId={{A6E8EC6D-C814-4D7D-9CCE-54FE06CCB75D}
AppName=FaixaLivre
AppVersion={#AppVersion}
AppPublisher=robertobegood-jpg
AppPublisherURL=https://github.com/robertobegood-jpg/FaixaLivre
AppSupportURL=https://github.com/robertobegood-jpg/FaixaLivre/issues
AppUpdatesURL=https://github.com/robertobegood-jpg/FaixaLivre/releases
DefaultDirName={localappdata}\Programs\FaixaLivre
DefaultGroupName=FaixaLivre
DisableProgramGroupPage=yes
LicenseFile=..\..\LICENSE
OutputDir=..\..\dist
#ifdef OutputBaseFilename
OutputBaseFilename={#OutputBaseFilename}
#elif AppArch == "arm64"
OutputBaseFilename=FaixaLivre-{#AppVersion}-windows-arm64-setup
#elif AppArch == "x64"
OutputBaseFilename=FaixaLivre-{#AppVersion}-windows-x64-setup
#else
#error Unsupported AppArch; expected x64 or arm64
#endif
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\FaixaLivre.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
#if AppArch == "arm64"
; Inno Setup 6.3 architecture identifier for native Arm64 Windows.
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#elif AppArch == "x64"
; x64compatible also permits x64 emulation on Arm64 Windows, preserving the
; behavior of existing x64 installers.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#else
#error Unsupported AppArch; expected x64 or arm64
#endif
PrivilegesRequired=lowest
#ifdef InstallerTest
Uninstallable=no
#endif
CloseApplications=yes

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
#ifdef SourceDir
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "*.pdb,faixalivre.portable,profile\*"; Flags: ignoreversion recursesubdirs createallsubdirs
#elif AppArch == "arm64"
Source: "..\..\build\windows\arm64\runner\Release\*"; DestDir: "{app}"; Excludes: "*.pdb,faixalivre.portable,profile\*"; Flags: ignoreversion recursesubdirs createallsubdirs
#elif AppArch == "x64"
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "*.pdb,faixalivre.portable,profile\*"; Flags: ignoreversion recursesubdirs createallsubdirs
#else
#error Unsupported AppArch; expected x64 or arm64
#endif

#ifndef InstallerTest
[Icons]
Name: "{autoprograms}\FaixaLivre"; Filename: "{app}\FaixaLivre.exe"; AppUserModelID: "{#AppUserModelId}"
Name: "{autodesktop}\FaixaLivre"; Filename: "{app}\FaixaLivre.exe"; AppUserModelID: "{#AppUserModelId}"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\{#AppUserModelId}"; ValueType: string; ValueName: "DisplayName"; ValueData: "FaixaLivre"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\{#AppUserModelId}"; ValueType: string; ValueName: "IconUri"; ValueData: "{app}\data\flutter_assets\assets\app_icon.png"; Flags: uninsdeletekey

[Run]
Filename: "{app}\FaixaLivre.exe"; Description: "{cm:LaunchProgram,FaixaLivre}"; Flags: nowait postinstall skipifsilent

#endif
