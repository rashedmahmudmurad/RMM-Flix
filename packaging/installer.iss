; RMM Flix installer - Inno Setup 6.3+ / 7.
; Built by packaging\build.ps1, which passes StageDir, OutDir, AppVersion, NumVersion and IconFile.

#ifndef StageDir
  #error StageDir is not defined - build with packaging\build.ps1
#endif
#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef NumVersion
  #define NumVersion "0.0.0"
#endif
#ifndef OutDir
  #define OutDir "out"
#endif
#define AppName "RMM Flix"
#define AppExe "RMMFlix.exe"
#define RepoUrl "https://github.com/rashedmahmudmurad/RMM-Flix"
; Data folder and mutex: passed by build.ps1 (test builds: RMMFlix-Test); defaults are the release values.
#ifndef DataDirName
  #define DataDirName "RMMFlix"
#endif
#ifndef AppMutexName
  #define AppMutexName "RMMFlix-Running"
#endif
; Previous product data/app identities are retained for safe migration and upgrades. Test builds use their -Test forms.
#ifndef LegacyDataDirName
  #define LegacyDataDirName "OrbitPlayer"
#endif
#ifndef LegacyDataDir2Name
  #define LegacyDataDir2Name "SamOnlineMPV"
#endif
#define LegacyExe "OrbitPlayer.exe"
#define LegacyExe2 "SamOnline-MPV.exe"
; Test builds (/DTestBuild=1) install side by side with the release: own AppId, name and install folder.
#ifdef TestBuild
  #define BaseAppName AppName
  #undef AppName
  #define AppName BaseAppName + " Test"
  #define AppIdGuid "{{8F4A2C61-3B7E-4D19-A6C5-2E9B1D7F4A03}"
  #define LegacyAppName "Orbit Player Test"
#else
  #define AppIdGuid "{{C792B958-92A3-4E88-AC17-271CC6A2896B}"
  #define LegacyAppName "Orbit Player"
#endif

[Setup]
AppId={#AppIdGuid}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=RMM Flix
AppPublisherURL={#RepoUrl}
AppSupportURL={#RepoUrl}/issues
AppUpdatesURL={#RepoUrl}/releases
VersionInfoVersion={#NumVersion}.0
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; an upgrade from the previous product name gets the new Start Menu folder (the old one is removed in [InstallDelete])
UsePreviousGroup=no
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutDir}
OutputBaseFilename=RMM-Flix-Setup-{#AppVersion}
#ifdef IconFile
SetupIconFile={#IconFile}
#endif
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
AppMutex={#AppMutexName},{#LegacyDataDirName}-Running

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[InstallDelete]
; upgrade from the previous product name: its launcher and shortcuts (the new ones come from [Icons])
Type: files; Name: "{app}\{#LegacyExe}"
Type: files; Name: "{app}\{#LegacyExe2}"
Type: filesandordirs; Name: "{autoprograms}\{#LegacyAppName}"
Type: files; Name: "{autodesktop}\{#LegacyAppName}.lnk"
Type: filesandordirs; Name: "{autoprograms}\SamOnline MPV"
Type: files; Name: "{autodesktop}\SamOnline MPV.lnk"

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\{#AppName} Settings"; Filename: "{app}\{#AppExe}"; Parameters: "--setup"
Name: "{group}\{#AppName} Read Me"; Filename: "{app}\README.txt"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

[Code]
// Settings, bookmarks, history, search indexes and caches live in %LOCALAPPDATA%\{#DataDirName} (test builds use their
// own folder). The data folder of the previous product name is migrated once by the launcher and kept as
// {#LegacyDataDirName}.migrated (rollback copy); one that was never migrated is this app's data too. Uninstall keeps
// all of them unless the user chooses to delete them and confirms that a second time. Silent uninstalls always keep them.
procedure AddIfExists(var Dirs: TArrayOfString; var List: String; Dir: String);
begin
  if not DirExists(Dir) then Exit;
  SetArrayLength(Dirs, GetArrayLength(Dirs) + 1);
  Dirs[GetArrayLength(Dirs) - 1] := Dir;
  List := List + Dir + #13#10;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Dirs: TArrayOfString;
  List, Failed: String;
  I: Integer;
begin
  if CurUninstallStep <> usPostUninstall then Exit;
  List := '';
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#DataDirName}'));
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#DataDirName}.migrating'));
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#LegacyDataDirName}.migrated'));
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#LegacyDataDirName}'));
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#LegacyDataDir2Name}.migrated'));
  AddIfExists(Dirs, List, ExpandConstant('{localappdata}\{#LegacyDataDir2Name}'));
  if UninstallSilent or (GetArrayLength(Dirs) = 0) then Exit;
  if TaskDialogMsgBox('Keep your {#AppName} data?',
       'Your settings, bookmarks, watch history, search index and caches are stored in:' + #13#10 + List + #13#10 +
       'Keep them to continue where you left off if you install {#AppName} again.',
       mbConfirmation, MB_YESNO, ['Keep my data (recommended)', 'Delete my data'], 0) <> IDNO then Exit;
  if MsgBox('Permanently delete all {#AppName} data?' + #13#10#13#10 + List + #13#10 + 'This cannot be undone.',
            mbConfirmation, MB_YESNO or MB_DEFBUTTON2) <> IDYES then Exit;
  Failed := '';
  for I := 0 to GetArrayLength(Dirs) - 1 do
    if not DelTree(Dirs[I], True, True, True) then Failed := Failed + Dirs[I] + #13#10;
  if Failed <> '' then
    MsgBox('Some files could not be deleted:' + #13#10 + Failed, mbError, MB_OK);
end;
