; Key Condom installer for Windows (Inno Setup). Installs for the current user, no administrator rights.
#define V GetEnv("KC_VERSION")
[Setup]
AppId={{6E1B7C0A-5C1D-4C55-9A61-KEYCONDOM001}
AppName=Key Condom
AppVersion={#V}
AppPublisher=publik
AppPublisherURL=https://publikhq.com/key-condom
DefaultDirName={localappdata}\Programs\Key Condom
PrivilegesRequired=lowest
DisableProgramGroupPage=yes
DisableDirPage=yes
OutputDir=..\dist
OutputBaseFilename=key-condom-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName=Key Condom

[Files]
Source: "..\build\pyi\keycondom\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\Key Condom"; Filename: "{app}\keycondom.exe"; Parameters: "onboard"
Name: "{autoprograms}\Key Condom - Report a Bug"; Filename: "{app}\claw.exe"; Parameters: "report"; IconFilename: "{app}\keycondom.exe"

[Run]
Filename: "{app}\keycondom.exe"; Parameters: "onboard"; Description: "Set up Key Condom (sign in and add it to your agent)"; Flags: postinstall nowait skipifsilent
