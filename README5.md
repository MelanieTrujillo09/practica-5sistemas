# Práctica 5 - Servidor FTP en Windows Server (IIS)

Administración de Sistemas - UAS Facultad de Ingeniería Mochis
Alumna: Melanie Trujillo Espinoza

Script de PowerShell que instala y configura un servidor FTP con IIS (FTP Service) en Windows Server.

## Qué hace

- Acceso **anónimo**: solo lectura en `/general`.
- Acceso **autenticado**: escritura en `/general`, en la carpeta de su grupo y en su carpeta personal.
- Grupos: `reprobados` y `recursadores`.
- Creación masiva de usuarios y cambio de grupo.
- Idempotente: se puede ejecutar varias veces sin romper la configuración.

Al iniciar sesión, cada usuario ve en la raíz del FTP:

```
/
|-- general/
|-- reprobados/  (o recursadores/, según su grupo)
'-- nombre_usuario/
```

## Cómo usarlo

En el servidor, con PowerShell como Administrador:

```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force
.\configurar_ftp_windows.ps1
```

Menú del script:

| Opción | Acción |
|---|---|
| 1 | Instalar y configurar el servidor FTP (IIS, grupos, carpetas, permisos, sitio, firewall) |
| 2 | Crear usuarios (creación masiva: nombre, contraseña y grupo) |
| 3 | Cambiar un usuario de grupo |
| 4 | Verificar estado y usuarios |
| 0 | Salir |

Las contraseñas deben cumplir la complejidad de Windows (8 caracteres o más, con mayúscula, minúscula, número y símbolo).

## Cómo probarlo

Desde un cliente (se usa `curl.exe` porque el comando `ftp` de Windows no soporta modo pasivo):

```powershell
curl.exe ftp://IP_DEL_SERVIDOR/general/ --user anonymous:
curl.exe -T archivo.txt ftp://IP_DEL_SERVIDOR/general/ --user usuario:contraseña
```

## Diseño

- Aislamiento de usuarios de IIS (`IsolateAllDirectories`): la raíz de cada usuario es `C:\FTP\LocalUser\<usuario>` y la del anónimo `C:\FTP\LocalUser\Public`.
- Las carpetas compartidas se publican como directorios virtuales de IIS hacia `C:\FTP\data\general`, `C:\FTP\data\reprobados` y `C:\FTP\data\recursadores`.
- Permisos NTFS con `icacls`, usando SID para las cuentas integradas (funciona en cualquier idioma de Windows).
- Reglas de autorización FTP: anónimo = Read; grupos = Read + Write.
- Puerto 21 y puertos pasivos 50000-50100 abiertos en el firewall.
