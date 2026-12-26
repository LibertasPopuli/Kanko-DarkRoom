; Kurulum programı. CI'da: iscc /DAppVersion=1.2.3 windows\installer.iss
#ifndef AppVersion
  #error AppVersion gerekli
#endif
#define Exe "KankoDarkRoom.exe"

[Setup]
; Kalıcı kimlik: değişirse güncelleme eskisinin üstüne değil yanına kurulur.
AppId={{8E0B6C52-6D0C-4C5B-9B5E-3F1B7A2D94C6}
AppName=Kanko DarkRoom
AppVersion={#AppVersion}
AppPublisher=LibertasPopuli
AppPublisherURL=https://github.com/LibertasPopuli/Kanko-DarkRoom
; Kullanıcı klasörüne kurulur; güncellemeler yönetici izni istemez.
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Kanko DarkRoom
DisableProgramGroupPage=yes
DisableDirPage=auto
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
CloseApplications=no
UninstallDisplayIcon={app}\{#Exe}
SetupIconFile=runner\resources\app_icon.ico
OutputDir=..\build\installer
OutputBaseFilename=KankoDarkRoom-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

; Dil her kurulumda sorulur; uygulama da seçilen dille açılır (language.txt).
[Languages]
Name: "tr"; MessagesFile: "compiler:Languages\Turkish.isl"
Name: "en"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
tr.Running=Kanko DarkRoom açık. Kapatıp Tamam'a bas.
en.Running=Kanko DarkRoom is running. Close it, then click OK.

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[UninstallDelete]
Type: files; Name: "{app}\language.txt"

[Icons]
Name: "{autoprograms}\Kanko DarkRoom"; Filename: "{app}\{#Exe}"
Name: "{autodesktop}\Kanko DarkRoom"; Filename: "{app}\{#Exe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#Exe}"; Description: "{cm:LaunchProgram,Kanko DarkRoom}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#Exe}"; Flags: nowait; Check: Relaunch

[Code]
const
  RunningMutex = 'KankoDarkRoomRunning'; // windows/runner/main.cpp

function Relaunch: Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:RELAUNCH|0}') = '1');
end;

// Güncellemede uygulamanın kapanmasını bekler. Başka bir penceresi hâlâ
// açıksa vazgeçer; kullanıcının işini asla zorla kapatmaz.
function InitializeSetup: Boolean;
var
  Tries: Integer;
begin
  Result := True;
  if WizardSilent then begin
    Tries := 0;
    while CheckForMutexes(RunningMutex) and (Tries < 60) do begin
      Sleep(250);
      Tries := Tries + 1;
    end;
    Result := not CheckForMutexes(RunningMutex);
  end else
    while Result and CheckForMutexes(RunningMutex) do
      Result := MsgBox(CustomMessage('Running'), mbError, MB_OKCANCEL) = IDOK;
end;

// Seçilen dili uygulamaya bırakır; uygulama ilk açılışta okuyup siler.
// Sessiz güncelleme kullanıcının uygulamadaki seçimine dokunmaz.
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and
     (not WizardSilent or (ExpandConstant('{param:LANG|}') <> '')) then
    SaveStringToFile(ExpandConstant('{app}\language.txt'), ActiveLanguage, False);
end;
