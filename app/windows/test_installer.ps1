# CI: kurulum programını ve güncelleme akışını gerçek uygulamayla dener.
$ErrorActionPreference = 'Stop'
$setup = Resolve-Path build\installer\KankoDarkRoom-Setup.exe
$dir = "$env:LOCALAPPDATA\Programs\Kanko DarkRoom"
$photo = Resolve-Path ..\engine\tests\data\quad.heic
$quiet = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'

function Install($extra) { (Start-Process $setup ($quiet + $extra) -Wait -PassThru).ExitCode }
function Running { @(Get-Process KankoDarkRoom -ErrorAction SilentlyContinue).Count }
function Check($ok, $what) { if (-not $ok) { throw "BAŞARISIZ: $what" }; Write-Host "tamam: $what" }

Check ((Install '/LANG=en') -eq 0) 'ilk kurulum'
Check ((Get-Content "$dir\language.txt") -eq 'en') 'kurulumda seçilen dil yazıldı'
Check (Test-Path "$dir\unins000.exe") 'kurulu sürüm işareti'
Check (Test-Path "$dir\vcruntime140.dll") 'Visual C++ kitaplığı pakette'

$app = Start-Process "$dir\KankoDarkRoom.exe" "`"$photo`"" -PassThru
Start-Sleep 12
Check (-not $app.HasExited) 'uygulama açılıyor'
$prefs = Get-ChildItem $env:APPDATA -Recurse -Filter prefs.json -ErrorAction SilentlyContinue |
  Where-Object FullName -Match 'kanko' | Select-Object -First 1
Check ((Get-Content $prefs.FullName -Raw | ConvertFrom-Json).language -eq 'en') 'uygulama kurulum dilini aldı'
Check (-not (Test-Path "$dir\language.txt")) 'dil seçimi bir kez uygulanıyor'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$img = New-Object Drawing.Bitmap $b.Width, $b.Height
try {
  [Drawing.Graphics]::FromImage($img).CopyFromScreen(0, 0, 0, 0, $img.Size)
  $img.Save("$PWD\build\ekran.png")
} catch { Write-Host "Ekran görüntüsü alınamadı: $_" }

Check ((Install @()) -ne 0) 'uygulama açıkken güncelleme vazgeçiyor'
Check (-not $app.HasExited) 'açık uygulama kapatılmadı'

# Uygulamadaki sıra: kurulum başlar, ardından uygulama kapanır.
$s = Start-Process $setup ($quiet + '/RELAUNCH=1') -PassThru
Start-Sleep 2
$app.CloseMainWindow() | Out-Null
$null = $app.WaitForExit(8000)
Check $app.HasExited 'uygulama pencereden kapanıyor'
$null = $s.WaitForExit(60000)
Check ($s.HasExited -and $s.ExitCode -eq 0) 'güncelleme kuruldu'
Check (-not (Test-Path "$dir\language.txt")) 'güncelleme dile dokunmuyor'
Start-Sleep 5
Check ((Running) -eq 1) 'uygulama yeniden açıldı'

Get-Process KankoDarkRoom | Stop-Process -Force
Start-Sleep 1
$null = Start-Process "$dir\unins000.exe" $quiet -Wait
Start-Sleep 2
Check (-not (Test-Path "$dir\KankoDarkRoom.exe")) 'kaldırma'
