# Taurus FTP Server demo

This Delphi console demo runs an FTP server on Windows using Indy and TaurusTLS. Open `TaurusFTPServer.dproj` in RAD Studio with Indy and TaurusTLS available to the compiler. The demo asks TaurusTLS to load OpenSSL automatically and uses TLS 1.2 as its minimum TLS version.

Run `TaurusFTPServer.exe` from the directory containing your configuration and certificate files. The demo reads `server.ini` and the optional `virtual_servers.ini` from the process working directory. If `server.ini` is missing, the demo writes one with default settings and then uses it immediately. Supply the certificate files before starting the server, and restart the demo after changing its configuration.

The explicit listener uses TCP port **21**. Clients can negotiate TLS with `AUTH TLS`. The optional implicit listener uses TCP port **990** and starts TLS when the client connects. The listener ports are fixed in the demo.

## `server.ini`

Boolean settings use `1` to enable and `0` to disable, as written by Delphi's `TIniFile.WriteBool`.

### `[Server]`

| Key | Default | Behavior |
| --- | --- | --- |
| `Require_TLS`                                    | `1`     | Requires TLS negotiation before login on port 21. With `0`, port 21 accepts both plaintext FTP and explicit FTPS.                                                        |
| `ImplicitSSL`                                    | `1`     | Enables the implicit FTPS listener on port 990.                                                                                                                          |
| `Require_Client_Certificate`                     | `0`     | Requires a trusted client certificate during the TLS handshake on either listener. The demo sets the verification depth to 3 when enabled. FTP login still applies.      |
| `Permit_CCC_Clear_Command_Connection_In_TLS_FTP` | `0`     | Allows an authenticated client to use `CCC` to return the TLS-protected control connection to plaintext.                                                                 |
| `Allow_Anonymous_FTP`                            | `0`     | Allows read-only login using Indy's anonymous account names `anonymous`, `ftp`, and `guest`. Use a nonempty email-style password.                                        |
| `Anonymous_Root_Directory`                       | Empty   | Sets the anonymous FTP root. See the values below. This setting applies when anonymous FTP is enabled.                                                                   |
| `Password_Attempts`                              | `3`     | Disconnects a client after this many failed password attempts on the control connection. Set `0` to disable this limit.                                                  |
| `Delay_On_Failed_Password_Attempt`               | `3000`  | Delay in milliseconds before Indy replies to a failed anonymous password attempt. The demo's Windows-account login path does not apply this delay. Set `0` for no delay. |
| `PASV_Bound_Port_Minimum`                        | `0`     | Lower bound for passive data ports. Set both bounds to `0` for OS-assigned ports, or set both to nonzero ports with the minimum strictly below the maximum.              |
| `PASV_Bound_Port_Maximum`                        | `0`     | Upper bound for passive data ports. Applies to both `PASV` and `EPSV`.                                                                                                   |
| `No_PORT_Requests_To_Ports_In_Reserved_Range`    | `1`     | Rejects active-mode data requests to destination ports 1 through 1024.                                                                                                   |
| `Do_Not_Accept_PORT_Transfers`                   | `0`     | Blocks active-mode transfer requests via `PORT` and `EPRT`. Passive transfers are available.                                                                             |
| `Require_PORT_Connection_From_Same_IP_Address`   | `1`     | Requires the active-mode destination IP to match the control connection client's IP.                                                                                     |
| `Require_PASV_Connection_From_Same_IP_Address`   | `1`     | Requires the client opening a passive data connection to have the same IP as the control connection client.                                                              |
| `Disable_SYST_Command`                           | `0`     | Disables the FTP `SYST` command, which reports the server's system type.                                                                                                 |
| `Disable_STAT_Command`                           | `0`     | Disables the FTP `STAT` command, which reports status and can return a directory listing on the control connection.                                                      |
| `Allow_Compression`                              | `1`     | Makes zlib compression available for clients that request `MODE Z`.                                                                                                      |
| `Allow_File_Checksums`                           | `1`     | Makes Indy's supported file checksum commands available. The algorithms offered depend on the Indy build and its crypto settings.                                        |
| `SupportXAUTH`                                   | `0`     | Enables Indy's legacy `XAUT` greeting advertisement where supported. TLS settings still govern connection security.                                                      |
| `Unix_Emulation`                                 | `1`     | Uses Unix-style `LIST` output and the Unix system type. Set `0` for DOS-style listings and system type.                                                                  |

#### Anonymous root values

| Value | Behavior |
| --- | --- |
| Omitted or empty | Creates a unique `TaurusFTP-*` directory under the process's existing `%TEMP%` directory. The demo attempts to remove it on shutdown if it is empty. |
| A directory path, such as `C:\FTP\Public` | Uses that directory as the root. It must already exist. Relative paths are resolved from the process working directory. |
| `$PublicDocuments` | Uses the existing Windows Public Documents directory. The token is case-insensitive. |

Regular users authenticate with Windows credentials and start in their Windows Documents directory. FTP paths beginning with `/` start at the session's root. Relative paths start at that session's working directory. The demo rejects reparse points, including junctions and symbolic links, in paths within the root.

### `[Certificate]`

These settings apply to the default TLS identity on both listeners.

| Key | In a generated file | If the key is missing | Behavior |
| --- | --- | --- | --- |
| `CertificateFile` | `ssl-cert.pem` in the working directory | `localhost.crt` in the working directory | Server certificate or PEM certificate chain presented to clients. |
| `KeyFile` | `ssl-key.pem` in the working directory | `localhost.key` in the working directory | Private key matching the server certificate. |
| `RootCertFile` | Empty | Empty | Optional CA bundle loaded into the TLS verification store. Include the appropriate CA here when verifying client certificates issued by a private CA. |
| `DH_Parameters` | Empty | Empty | Optional PEM file containing Diffie–Hellman parameters for TLS cipher suites that use them. |
| `Password` | Empty | `testinfg` | Passphrase supplied to TaurusTLS when it requests one for an encrypted certificate or key file. The same setting is used for the default and virtual certificates. |

A minimal configuration with read-only access to Windows Public Documents looks like this. The other settings use the defaults above.

```ini
[Server]
Require_TLS=1
ImplicitSSL=1
Allow_Anonymous_FTP=1
Anonymous_Root_Directory=$PublicDocuments

[Certificate]
CertificateFile=ssl-cert.pem
KeyFile=ssl-key.pem
Password=
```

## `virtual_servers.ini`

Use this optional file to load additional TLS certificates for Server Name Indication (SNI). Each section describes one certificate. Use a descriptive section name. TaurusTLS matches the hostname sent by the client against the loaded certificates, using the names in the certificate.

| Key | Behavior |
| --- | --- |
| `CertificateFile` | Server certificate or PEM certificate chain. This value and `KeyFile` must both be present and nonempty for the section to load. |
| `KeyFile` | Matching private key. |
| `RootCertFile` | Optional CA bundle for verification with this virtual certificate. Defaults to empty. |
| `DH_Parameters` | Optional PEM Diffie–Hellman parameters for this virtual certificate. Defaults to empty. |

```ini
[files.example.com]
CertificateFile=files-cert.pem
KeyFile=files-key.pem
RootCertFile=
DH_Parameters=
```

Clients that omit SNI receive the default certificate from `server.ini`. With virtual certificates loaded, a supplied SNI hostname must match a virtual certificate or the default certificate. The virtual server configuration selects certificates on the same listeners and uses the same FTP login and root settings.
