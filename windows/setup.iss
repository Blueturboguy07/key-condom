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

[Code]
// An update: the person has the skill file already. The card "Found a bug? Have an idea?" opens after the installer, one time
// (claw.exe keeps the mark). With "Set up Key Condom" ticked, the setup shows the card at its end.
var
  SetsUp: Boolean;

function HasSkill: Boolean;
var
  Home: String;
begin
  Home := GetEnv('USERPROFILE');
  Result := FileExists(Home + '\.claude\skills\key-condom\SKILL.md') or FileExists(Home + '\.codex\skills\key-condom\SKILL.md');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  if (CurPageID = wpFinished) and (WizardForm.RunList.Items.Count > 0) then    // a silent installation has an empty list
    SetsUp := WizardForm.RunList.Checked[0];
  Result := True;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Code: Integer;
begin
  if (CurStep = ssDone) and HasSkill and not SetsUp then
    Exec(ExpandConstant('{app}\claw.exe'), 'step menu', '', SW_SHOWNORMAL, ewNoWait, Code);
end;
