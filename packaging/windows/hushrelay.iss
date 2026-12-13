; Per-user Windows installer for Hushrelay. It installs exactly the managed layout
; that .github/release/install-windows.ps1 creates and src/windows_updater.rs updates:
;
;   %APPDATA%\hushrelay\versions\<version>\hushrelay.exe
;   %APPDATA%\hushrelay\versions\<version>\hushrelay.com  (the console entry point)
;   %APPDATA%\hushrelay\bin\hushrelay.com  (on the user's PATH)
;   %APPDATA%\hushrelay\current-version
;   %APPDATA%\hushrelay\install.json  (the direct-install receipt)
;   %APPDATA%\hushrelay\THIRD_PARTY_NOTICES.md  (third-party model and component notices)
;   Start Menu\Programs\Hushrelay.lnk  (description "Hushrelay managed install")
;
; so the app keeps updating itself from the release service afterwards. The
; uninstaller lives outside versions\ because the updater prunes old version
; directories. Settings, logs, history, and models stay on uninstall, as with
; install-windows.ps1 -Uninstall.
;
; Compile with scripts/build-windows-installer.ps1, which passes:
;   /DAppVersion=2.3.0 /DArch=x64|arm64 /DExecutable=<hushrelay.exe> /DConsole=<hushrelay.com>
;   /DOutputDir=<dir> [/DSignedEngineDir=<dir of the signed uninst-*.e32>]
; Console is left out only to wrap a release published before hushrelay.com.

#ifndef AppVersion
  #error Pass /DAppVersion=<version>
#endif
#ifndef Arch
  #error Pass /DArch=x64 or /DArch=arm64
#endif
#ifndef Executable
  #error Pass /DExecutable=<path to hushrelay.exe>
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

#if Arch == "x64"
  #define AllowedArchitectures "x64os"
#elif Arch == "arm64"
  #define AllowedArchitectures "arm64"
#else
  #error Arch must be x64 or arm64
#endif

[Setup]
; Keep this AppId forever: it names the Apps & Features entry that
; src/windows_updater.rs keeps current after self-updates.
AppId={{6ED48C92-5177-41F4-B8D6-37B7B02CFDF4}
AppName=Hushrelay
AppVersion={#AppVersion}
AppVerName=Hushrelay {#AppVersion}
AppPublisher=Anomaly Innovations, Inc.
AppPublisherURL=https://hushrelay.dev/
AppSupportURL=https://github.com/Virtus-RT/Hushrelay/issues
AppUpdatesURL=https://github.com/Virtus-RT/Hushrelay/releases
PrivilegesRequired=lowest
ArchitecturesAllowed={#AllowedArchitectures}
ArchitecturesInstallIn64BitMode={#AllowedArchitectures}
DefaultDirName={userappdata}\hushrelay
DisableDirPage=yes
UsePreviousAppDir=no
DisableProgramGroupPage=yes
DisableReadyPage=yes
DisableWelcomePage=yes
UninstallFilesDir={app}\uninstall
UninstallDisplayName=Hushrelay
UninstallDisplayIcon={app}\uninstall\hushrelay.ico
SetupIconFile=..\..\resources\windows\hushrelay.ico
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#OutputDir}
OutputBaseFilename=hushrelay-setup-{#AppVersion}-windows-{#Arch}
CloseApplications=yes
RestartApplications=no
; Adding or removing bin on PATH reaches new terminals without signing out.
ChangesEnvironment=yes
MinVersion=10.0
; Setup runs from a copy of its engine that it extracts to %TEMP%, and the
; uninstaller it writes is another copy of it. Smart App Control
; (VerifiedAndReputableDesktop) blocks an unsigned copy ("Unable to execute
; file in the temporary directory", error 4551), so the engine must be signed.
; SignedUninstaller embeds a signature in it: scripts/build-windows-installer.ps1
; compiles once with -ExtractSignedEngine to leave the unsigned engine ISCC asks
; to have signed, and again with -SignedEngineDir pointing at the signed file.
; Without the define (Test builds) the compile is unchanged and unsigned.
#ifdef SignedEngineDir
SignedUninstaller=yes
SignedUninstallerDir="{#SignedEngineDir}"
#endif

[Files]
Source: "{#Executable}"; DestDir: "{app}\versions\{#AppVersion}"; DestName: "hushrelay.exe"; Flags: ignoreversion
#ifdef Console
Source: "{#Console}"; DestDir: "{app}\versions\{#AppVersion}"; DestName: "hushrelay.com"; Flags: ignoreversion
Source: "{#Console}"; DestDir: "{app}\bin"; DestName: "hushrelay.com"; Flags: ignoreversion
#endif
Source: "..\..\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\resources\windows\hushrelay.ico"; DestDir: "{app}\uninstall"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Hushrelay"; Filename: "{app}\versions\{#AppVersion}\hushrelay.exe"; Parameters: "app"; WorkingDir: "{%USERPROFILE|{app}}"; Comment: "Hushrelay managed install"

[Run]
Filename: "{app}\versions\{#AppVersion}\hushrelay.exe"; Parameters: "app"; Description: "Open Hushrelay"; Flags: postinstall nowait skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}\versions"
Type: filesandordirs; Name: "{app}\updates"
Type: filesandordirs; Name: "{app}\bin"
Type: files; Name: "{app}\current-version"
Type: files; Name: "{app}\current-version.partial"
Type: files; Name: "{app}\install.json"

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
  { Installs this version whatever is installed now: versions are never
    compared, and the self-updater follows the channel's current release. }
end;

procedure StopManagedHushrelay();
var
  ResultCode: Integer;
  Versions, Bin: String;
begin
  Versions := ExpandConstant('{app}\versions\');
  StringChangeEx(Versions, '''', '''''', True);
  Bin := ExpandConstant('{app}\bin\');
  StringChangeEx(Bin, '''', '''''', True);
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -WindowStyle Hidden -Command "Get-Process hushrelay -ErrorAction SilentlyContinue | ' +
    'Where-Object { $_.Path -and ($_.Path.StartsWith(''' + Versions + ''', [StringComparison]::OrdinalIgnoreCase) -or ' +
    '$_.Path.StartsWith(''' + Bin + ''', [StringComparison]::OrdinalIgnoreCase)) } | ' +
    'Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

{ An earlier version left running would hold the instance lock. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopManagedHushrelay();
  Result := '';
end;

function MoveFileExW(lpExistingFileName, lpNewFileName: String; dwFlags: DWORD): BOOL;
  external 'MoveFileExW@kernel32.dll stdcall';
function CreateFileW(
  lpFileName: String;
  dwDesiredAccess, dwShareMode: DWORD;
  lpSecurityAttributes: Longint;
  dwCreationDisposition, dwFlagsAndAttributes: DWORD;
  hTemplateFile: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function FlushFileBuffers(hFile: THandle): BOOL;
  external 'FlushFileBuffers@kernel32.dll stdcall';
function CloseHandle(hObject: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

const
  HUSHRELAY_MOVEFILE_REPLACE_EXISTING = $1;
  HUSHRELAY_MOVEFILE_WRITE_THROUGH = $8;
  HUSHRELAY_GENERIC_WRITE = $40000000;
  HUSHRELAY_FILE_SHARE_READ = $1;
  HUSHRELAY_FILE_SHARE_WRITE = $2;
  HUSHRELAY_OPEN_EXISTING = 3;
  HUSHRELAY_FILE_ATTRIBUTE_NORMAL = $80;
  HUSHRELAY_INVALID_HANDLE_VALUE = -1;

{ Flushes a newly extracted binary so the first launch does not stall waiting
  for Windows to flush dirty file-cache pages before image mapping. }
procedure FlushBinary(Path: String);
var
  Handle: THandle;
begin
  Handle := CreateFileW(Path, HUSHRELAY_GENERIC_WRITE, HUSHRELAY_FILE_SHARE_READ or HUSHRELAY_FILE_SHARE_WRITE,
    0, HUSHRELAY_OPEN_EXISTING, HUSHRELAY_FILE_ATTRIBUTE_NORMAL, 0);
  if Handle <> HUSHRELAY_INVALID_HANDLE_VALUE then
  begin
    try
      FlushFileBuffers(Handle);
    finally
      CloseHandle(Handle);
    end;
  end;
end;

{ Replaces Path with Partial atomically (never deleting Path before replacing). }
procedure ReplaceAtomically(Partial, Path: String);
begin
  if not MoveFileExW(Partial, Path, HUSHRELAY_MOVEFILE_REPLACE_EXISTING or HUSHRELAY_MOVEFILE_WRITE_THROUGH) then
  begin
    DeleteFile(Partial);
    RaiseException('Could not replace ' + Path);
  end;
end;

{ Replaces Path with Contents through a .partial file. }
procedure WriteAtomically(Path, Contents: String);
var
  Partial: String;
begin
  Partial := Path + '.partial';
  DeleteFile(Partial);
  if not SaveStringToFile(Partial, Contents, False) then
    RaiseException('Could not write ' + Partial);
  ReplaceAtomically(Partial, Path);
end;

{ The same as UTF-8 without a byte order mark: SaveStringToFile writes the
  ANSI code page, which turns a non-ASCII profile path in install.json into
  bytes Hushrelay can't read, so the install stopped updating itself (#1352). }
procedure WriteUtf8Atomically(Path, Contents: String);
var
  Partial: String;
  Lines: TArrayOfString;
begin
  Partial := Path + '.partial';
  DeleteFile(Partial);
  SetArrayLength(Lines, 1);
  Lines[0] := Contents;
  if not SaveStringsToUTF8FileWithoutBOM(Partial, Lines, False) then
    RaiseException('Could not write ' + Partial);
  ReplaceAtomically(Partial, Path);
end;

{ Path's entries compared case-insensitively, ignoring a trailing backslash. }
function NormalPath(Path: String): String;
begin
  Result := ';' + AnsiLowercase(Path) + ';';
  StringChangeEx(Result, '\;', ';', True);
end;

function PathHas(Path, Folder: String): Boolean;
begin
  Result := Pos(';' + AnsiLowercase(Folder) + ';', NormalPath(Path)) > 0;
end;

{ Puts bin, where hushrelay.com lives, on the user's PATH, so a terminal runs `hushrelay`
  as the console program that waits for hushrelay.exe. }
procedure AddBinToPath();
var
  Path, Bin: String;
begin
  Bin := ExpandConstant('{app}\bin');
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then
    Path := '';
  if PathHas(Path, Bin) then
    exit;
  if (Path <> '') and (Copy(Path, Length(Path), 1) <> ';') then
    Path := Path + ';';
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Path + Bin);
end;

procedure RemoveBinFromPath();
var
  Path, Bin, Entry, Kept: String;
  At: Integer;
begin
  Bin := ExpandConstant('{app}\bin');
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then
    exit;
  if not PathHas(Path, Bin) then
    exit;
  { Rebuilt without the entry; the comparison form loses the original case. }
  Path := Path + ';';
  Kept := '';
  while Path <> '' do
  begin
    At := Pos(';', Path);
    Entry := Copy(Path, 1, At - 1);
    Delete(Path, 1, At);
    if (Entry <> '') and not PathHas(Entry, Bin) then
    begin
      if Kept <> '' then
        Kept := Kept + ';';
      Kept := Kept + Entry;
    end;
  end;
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Kept);
end;

{ Launch at login names a version's hushrelay.exe, as src/windows/login_item.rs
  writes it. Point an enabled one at this version, as the app's updater does,
  so signing in doesn't start the version this replaced. A value outside the
  managed versions folder is the user's and stays; a disabled one stays off. }
procedure FollowLaunchAtLogin();
var
  Command: String;
begin
  if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hushrelay', Command) and
     (Pos(LowerCase(ExpandConstant('{app}\versions\')), LowerCase(Command)) > 0) then
    RegWriteStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hushrelay',
      '"' + ExpandConstant('{app}\versions\{#AppVersion}\hushrelay.exe') + '" app --hidden');
end;

{ Point current-version at this version only once its files are in place,
  then mark the install as direct so the app updates itself
  (docs/plans/release-service.md). }
procedure CurStepChanged(CurStep: TSetupStep);
var
  Root: String;
begin
  if CurStep = ssPostInstall then
  begin
    FlushBinary(ExpandConstant('{app}\versions\{#AppVersion}\hushrelay.exe'));
#ifdef Console
    FlushBinary(ExpandConstant('{app}\versions\{#AppVersion}\hushrelay.com'));
    FlushBinary(ExpandConstant('{app}\bin\hushrelay.com'));
#endif
    WriteAtomically(ExpandConstant('{app}\current-version'), '{#AppVersion}' + #10);
    Root := ExpandConstant('{app}');
    StringChangeEx(Root, '\', '\\', True);
    WriteUtf8Atomically(ExpandConstant('{app}\install.json'),
      '{"app":"hushrelay","artifact":"desktop","channel":"stable","method":"direct","root":"' + Root + '"}');
    FollowLaunchAtLogin();
#ifdef Console
    AddBinToPath();
#endif
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    { Self-updates run from newer version directories this uninstaller did
      not create, so stop any Hushrelay running from the managed layout. }
    StopManagedHushrelay();
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hushrelay', Command) and
       (Pos(LowerCase(ExpandConstant('{app}\versions\')), LowerCase(Command)) > 0) then
      RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Hushrelay');
    RemoveBinFromPath();
  end;
end;
