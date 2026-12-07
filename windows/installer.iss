[Setup]
AppName=SmartSpin2k Flasher
AppVersion={#GetEnv('APP_VERSION')}
AppPublisher=SmartSpin2k
AppPublisherURL=https://github.com/doudar/SmartSpin2kFlasher
DefaultDirName={autopf}\SmartSpin2k Flasher
DefaultGroupName=SmartSpin2k Flasher
OutputDir=..\
OutputBaseFilename=SmartSpin2kFlasher-windows-setup
SetupIconFile=runner\resources\app_icon.ico
UninstallDisplayIcon={app}\smartspin2k_flasher.exe
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
PrivilegesRequired=lowest
Uninstallable=not IsPortableUpdate

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\SmartSpin2k Flasher"; Filename: "{app}\smartspin2k_flasher.exe"; Check: not IsPortableUpdate
Name: "{group}\Uninstall SmartSpin2k Flasher"; Filename: "{uninstallexe}"; Check: not IsPortableUpdate
Name: "{autodesktop}\SmartSpin2k Flasher"; Filename: "{app}\smartspin2k_flasher.exe"; Tasks: desktopicon; Check: not IsPortableUpdate

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional icons:"

[Run]
Filename: "{app}\smartspin2k_flasher.exe"; Description: "Launch SmartSpin2k Flasher"; Flags: nowait postinstall skipifsilent
Filename: "{app}\smartspin2k_flasher.exe"; Flags: nowait; Check: IsFlasherUpdate

[Code]
function IsFlasherUpdate: Boolean;
begin
  Result := ExpandConstant('{param:FLASHERUPDATE|0}') = '1';
end;

function IsPortableUpdate: Boolean;
var
  InstallLocation: String;
begin
  Result := False;
  if IsFlasherUpdate then
  begin
    Result := not RegQueryStringValue(HKCU,
      'Software\Microsoft\Windows\CurrentVersion\Uninstall\SmartSpin2k Flasher_is1',
      'InstallLocation', InstallLocation);
    if not Result then
      Result := CompareText(AddBackslash(InstallLocation),
        AddBackslash(ExpandConstant('{param:DIR|}'))) <> 0;
  end;
end;
