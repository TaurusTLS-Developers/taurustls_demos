program TaurusFTPServer;

{$APPTYPE CONSOLE}
{$R *.res}
{$I TaurusTLSCompilerDefines.inc}

uses
  IdFIPS,
  IdExplicitTLSClientServerBase,
  IdCompressorZLib,
  IdFTPCommon,
  IdFTPList,
  IdFTPListOutput,
  IdFTPServer,
  IdFTPServerContextBase,
  IdStack,
  IdSSL,
  TaurusTLS,
  TaurusTLSLoader,
  System.Classes,
  System.IniFiles,
  System.IOUtils,
  System.Math,
  System.SysUtils,
  Winapi.ShlObj,
  WinApi.Windows;

const
  AnonymousRootKey = 'Anonymous_Root_Directory';

type
  TFTPControlContext = class(TIdFTPServerContext)
  private
    FRoot: String;
    FToken: THandle;
    procedure ClearLogin;
  protected
    procedure ReInitialize; override;
  public
    destructor Destroy; override;
  end;

  TFTPImpersonation = class(TInterfacedObject)
  private
    FActive: Boolean;
  public
    constructor Create(AToken: THandle);
    destructor Destroy; override;
  end;
  TFTPServerApp = class(TObject)
{$IFDEF USE_STRICT_PRIVATE_PROTECTED} strict{$ENDIF} private
    FAnonymousRoot: String;
    FTemporaryAnonymousRoot: String;
    FCompressor: TIdCompressorZLib;
    FIOExplicit: TTaurusTLSServerIOHandler;
    FIOImplicit: TTaurusTLSServerIOHandler;
    FFTPServExplicit: TIdFTPServer;
    FFTPServImplicit: TIdFTPServer;
    procedure SetupAnonymousRoot(AIni: TIniFile);
    procedure ftpsrvAfterLogin(ASender: TIdFTPServerContext);
    procedure ioOnGetPasswordEx(ASender: TObject; var VPassword: String;
      const AIsWrite: Boolean; var VOk: Boolean);
    procedure ftpsrvOnHostCheck(ASender: TIdFTPServerContext;
      const AHost: String; var VAccepted: Boolean);
    procedure ftpsrvOnLogin(ASender: TIdFTPServerContext;
      const AUsername, APassword: string; var AAuthenticated: Boolean);
    procedure ftpsrvOnClient(ASender: TIdFTPServerContext; const AID: String);
    procedure ftpsrvOnList(ASender: TIdFTPServerContext;
      const APath: TIdFTPFileName; ADirectoryListing: TIdFTPListOutput;
      const ACmd: String; const ASwitches: String);
    procedure ftpsrvOnMLST(ASender: TIdFTPServerContext;
      const APath: TIdFTPFileName; ADirectoryListing: TIdFTPListOutput);
    procedure ftpsrvOnPathProcess(ASender: TIdFTPServerContext;
      var VPath: TIdFTPFileName);
    procedure ftpsrvOnCWD(ASender: TIdFTPServerContext;
      var VDirectory: TIdFTPFileName);
    procedure ftpsrvOnMakeDirectory(ASender: TIdFTPServerContext;
      var VDirectory: TIdFTPFileName);
    procedure ftpsrvOnRemoveDirectory(ASender: TIdFTPServerContext;
      var VDirectory: TIdFTPFileName);
    procedure ftpsrvOnRenameFile(ASender: TIdFTPServerContext;
      const ARenameFromFile, ARenameToFile: TIdFTPFileName);
    procedure ftpsrvOnRetrieveFile(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var VStream: TStream);
    procedure ftpsrvOnStoreFile(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; AAppend: Boolean; var VStream: TStream);
    procedure ftpsrvOnDeleteFile(ASender: TIdFTPServerContext;
      const APathName: TIdFTPFileName);
    procedure ftpsrvOnGetFileDate(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var VFileDate: TDateTime);
    procedure ftpsrvOnSetModFileDate(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var AFileTime: TDateTime);
    procedure ftpsrvOnSetCreationFileDate(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var AFileTime: TDateTime);
    procedure ftpsrvOnFileExistCheck(ASender: TIdFTPServerContext;
      const APathName: TIdFTPFileName; var VExist: Boolean);
    procedure ftpsrvOnGetFileSize(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var VFileSize: Int64);
    procedure ftpsrvOnSiteUTIME(ASender: TIdFTPServerContext;
      const AFileName: TIdFTPFileName; var VLastAccessTime, VLastModTime,
      VCreateDate: TDateTime; var VAUth: Boolean);
    function SetupDefaultFTPServer(AIni: TIniFile): TIdFTPServer;
    function SetupIOHandler(AIni: TIniFile): TTaurusTLSServerIOHandler;
  public
    constructor Create;
    destructor Destroy; override;
  end;

var
  app: TFTPServerApp;

procedure FileNotFound(const APathName: String); {$IFDEF USE_INLINE}inline;
{$ENDIF}
begin
  raise Exception.Create(APathName + ' not found');
end;

procedure PermissionDenied; {$IFDEF USE_INLINE}inline; {$ENDIF}
begin
  raise Exception.Create('permission denied');
end;

function SetFileLastModifiedDateTime(const FileName: String;
  DateTime: TDateTime): Boolean; {$IFDEF USE_INLINE}inline; {$ENDIF}
begin
  Result := (FileName <> '') and TFile.Exists(FileName, False);
  if Result then
  begin
    TFile.SetLastWriteTime(FileName, DateTime);
  end;
end;
function SetFileCreationDateTime(const FileName: String; DateTime: TDateTime)
  : Boolean; {$IFDEF USE_INLINE}inline; {$ENDIF}
begin
  Result := (FileName <> '') and TFile.Exists(FileName, False);
  if Result then
  begin
    TFile.SetCreationTime(FileName, DateTime);
  end;
end;

procedure TFTPControlContext.ClearLogin;
begin
  FRoot := '';
  if FToken <> 0 then
  begin
    CloseHandle(FToken);
    FToken := 0;
  end;
end;

procedure TFTPControlContext.ReInitialize;
begin
  ClearLogin;
  inherited;
end;

destructor TFTPControlContext.Destroy;
begin
  ClearLogin;
  inherited;
end;

constructor TFTPImpersonation.Create(AToken: THandle);
begin
  inherited Create;
  FActive := ImpersonateLoggedOnUser(AToken);
  if not FActive then
    RaiseLastOSError;
end;

destructor TFTPImpersonation.Destroy;
begin
  if FActive and not RevertToSelf then
    Halt(1);
  inherited;
end;

function BeginFileAccess(ASender: TIdFTPServerContext): IInterface;
var
  LContext: TFTPControlContext;
begin
  Result := nil;
  LContext := ASender as TFTPControlContext;
  if not LContext.Authenticated or (LContext.FRoot = '') then
    PermissionDenied;

  case LContext.UserType of
    utNormalUser:
      begin
        if LContext.FToken = 0 then
          PermissionDenied;
        Result := TFTPImpersonation.Create(LContext.FToken);
      end;
    utAnonymousUser:
      begin
        if LContext.FToken <> 0 then
          PermissionDenied;
      end;
  else
    PermissionDenied;
  end;
end;

function RootExists(const ADirectory: String): Boolean;
var
  LAttributes: DWORD;
begin
  if not TDirectory.Exists(ADirectory, False) then
    Exit(False);
  if ADirectory = TPath.GetPathRoot(ADirectory) then
    Exit(True);
  // IOUtils attribute sets omit the Win32 reparse-point flag.
  LAttributes := Winapi.Windows.GetFileAttributes(PChar(ADirectory));
  Result := (LAttributes <> INVALID_FILE_ATTRIBUTES) and
    ((LAttributes and FILE_ATTRIBUTE_REPARSE_POINT) = 0);
end;

function CheckedRoot(const ADirectory: String): String;
var
  LVolumeRoot: String;
begin
  if ADirectory = '' then
    raise Exception.Create('FTP root directory is empty');
  Result := TPath.GetFullPath(ADirectory);
  LVolumeRoot := TPath.GetPathRoot(Result);
  Result := Result.TrimRight([TPath.DirectorySeparatorChar, TPath.AltDirectorySeparatorChar]);
  if Length(Result) < Length(LVolumeRoot) then
    Result := LVolumeRoot;
  if not RootExists(Result) then
    raise Exception.Create('FTP root must be an existing directory: ' + ADirectory);
end;

function FTPPathToLocalPath(const APath: String; ASender: TIdFTPServerContext;
  AAllowRoot: Boolean = True): String;
var
  LRoot, LPath, LPart, LName: String;
  LIndex, LStart: Integer;
  LAttributes, LError: DWORD;
begin
  LRoot := TFTPControlContext(ASender).FRoot;
  if not RootExists(LRoot) then
    FileNotFound('/');

  LPath := DOSPathToUnixPath(APath);
  if (LPath = '') or (LPath[1] <> '/') then
    PermissionDenied;

  Result := LRoot;
  LStart := 1;
  for LIndex := 1 to Length(LPath) + 1 do
  begin
    if (LIndex <= Length(LPath)) and (LPath[LIndex] <> '/') then
      Continue;
    LPart := Copy(LPath, LStart, LIndex - LStart);
    LStart := LIndex + 1;
    if (LPart = '') or (LPart = '.') then
      Continue;
    if LPart = '..' then
    begin
      if Result = LRoot then
        PermissionDenied;
      Result := TPath.GetDirectoryName(Result);
      Continue;
    end;

    if not TPath.HasValidFileNameChars(LPart, False) then
      PermissionDenied;
    if CharInSet(LPart[Length(LPart)], [' ', '.']) then
      PermissionDenied;
    LName := UpperCase(TrimRight(Copy(LPart, 1, Pos('.', LPart + '.') - 1)));
    if (LName = 'CON') or (LName = 'PRN') or (LName = 'AUX') or
      (LName = 'NUL') or (LName = 'CONIN$') or (LName = 'CONOUT$') or
      ((Length(LName) = 4) and
       ((Copy(LName, 1, 3) = 'COM') or (Copy(LName, 1, 3) = 'LPT')) and
       (Pos(LName[4], '0123456789' + #$00B9 + #$00B2 + #$00B3) > 0)) then
      PermissionDenied;

    Result := TPath.Combine(Result, LPart);
    LAttributes := Winapi.Windows.GetFileAttributes(PChar(Result));
    if LAttributes = INVALID_FILE_ATTRIBUTES then
    begin
      LError := GetLastError;
      if LError <> ERROR_FILE_NOT_FOUND then
        PermissionDenied;
    end
    else if (LAttributes and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then
      PermissionDenied;
  end;
  if (Result = LRoot) and not AAllowRoot then
    PermissionDenied;
end;

function TryAddFTPListItem(const APath, AName: String; AListing: TIdFTPListOutput;
  AAnonymous: Boolean): Boolean;
var
  LItem: TIdFTPListOutputItem;
  LUnixPerm, LMSLTPerm: String;
  LAttributes: DWORD;
  LIsDir: Boolean;
begin
  LAttributes := Winapi.Windows.GetFileAttributes(PChar(APath));
  Result := (LAttributes <> INVALID_FILE_ATTRIBUTES) and
    ((LAttributes and FILE_ATTRIBUTE_REPARSE_POINT) = 0);
  if not Result then
    Exit;

  LItem := AListing.Add;
  LItem.FileName := AName;
  LIsDir := (LAttributes and FILE_ATTRIBUTE_DIRECTORY) <> 0;
  if LIsDir then
  begin
    LItem.ItemType := ditDirectory;
    LItem.SizeAvail := False;
    LItem.ModifiedDate := TDirectory.GetLastWriteTime(APath);
    LItem.LastAccessDate := TDirectory.GetLastAccessTime(APath);
    LItem.CreationDate := TDirectory.GetCreationTime(APath);
  end
  else
  begin
    LItem.ItemType := ditFile;
    LItem.ModifiedDate := TFile.GetLastWriteTime(APath);
    LItem.LastAccessDate := TFile.GetLastAccessTime(APath);
    LItem.CreationDate := TFile.GetCreationTime(APath);
    LItem.Size := TFile.GetSize(APath);
  end;
  if AAnonymous then
  begin
    LMSLTPerm := 'elr';
  end
  else
  begin
    LMSLTPerm := 'acdeflmprw';
  end;
  if (LAttributes and FILE_ATTRIBUTE_READONLY) <> 0 then
  begin
    LUnixPerm := 'r-';
    LMSLTPerm := StringReplace(LMSLTPerm, 'a', '', [rfReplaceAll]);
    // file may be APPE'd
    LMSLTPerm := StringReplace(LMSLTPerm, 'w', '', [rfReplaceAll]);
    // file may be STOR'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'p', '', [rfReplaceAll]);
    // dir may be RMD'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'm', '', [rfReplaceAll]);
    // dir may be MKD'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'f', '', [rfReplaceAll]);
    // file or dir may be RNFR'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'd', '', [rfReplaceAll]);
    // dir or file may be RMD'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'c', '', [rfReplaceAll]);
    // dir may be STOU'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'p', '', [rfReplaceAll]);
    // dir may be RMD'ed
  end
  else
  begin
    if AAnonymous then
    begin
      LUnixPerm := 'r-';
    end
    else
    begin
      LUnixPerm := 'rw';
    end;
  end;
  // x - execute bit - for directories, means that you can access it.
  if LIsDir then
  begin
    LUnixPerm := LUnixPerm + 'x';
    LMSLTPerm := StringReplace(LMSLTPerm, 'a', '', [rfReplaceAll]);
    // file may be APPE'd
    LMSLTPerm := StringReplace(LMSLTPerm, 'r', '', [rfReplaceAll]);
    // file may be RETR'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'w', '', [rfReplaceAll]);
    // file may be STOR'ed
  end
  else
  begin
    LUnixPerm := LUnixPerm + '-';
    LMSLTPerm := StringReplace(LMSLTPerm, 'e', '', [rfReplaceAll]);
    // dir may be CWD'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'l', '', [rfReplaceAll]);
    // dir may be LIST'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'm', '', [rfReplaceAll]);
    // dir may be MKD'ed
    LMSLTPerm := StringReplace(LMSLTPerm, 'p', '', [rfReplaceAll]);
    // dir may be RMD'ed
  end;
  LItem.MLISTPermissions := LMSLTPerm;
  LItem.UnixOwnerPermissions := LUnixPerm;
  LItem.UnixGroupPermissions := LUnixPerm;
  LItem.UnixOtherPermissions := LUnixPerm;
  LItem.WinAttribs := LAttributes;
end;

{ TFTPServerApp }

function TFTPServerApp.SetupDefaultFTPServer(AIni: TIniFile): TIdFTPServer;
begin
  Result := TIdFTPServer.Create(nil);
  Result.ContextClass := TFTPControlContext;
  Result.OnAfterUserLogin := ftpsrvAfterLogin;
  Result.Greeting.Text.Text := 'TaurusFTP Server..';
  Result.PASVBoundPortMin := AIni.ReadInteger('Server',
    'PASV_Bound_Port_Minimum', 0);
  Result.PASVBoundPortMax := AIni.ReadInteger('Server',
    'PASV_Bound_Port_Maximum', 0);
  Result.Compressor := FCompressor;
  { This must be set to 0 so PASV will work properly.  If left
    at its default, the data port will timeout doing PASV.  That
    is a serious thing since some FTP clients default to PASV or
    even will NOT support PORT transfers. }
  Result.DefaultDataPort := 0;
  // Make the special Unix value case-insensitive
  if AIni.ReadBool('Server', 'Unix_Emulation', True) then
  begin
    Result.DirFormat := ftpdfUnix;
  end
  else
  begin
    Result.DirFormat := ftpdfDOS;
  end;

  Result.FTPSecurityOptions.PasswordAttempts :=
    AIni.ReadInteger('Server', 'Password_Attempts', DEF_FTP_PASSWORDATTEMPTS);
  Result.FTPSecurityOptions.InvalidPassDelay :=
    AIni.ReadInteger('Server', 'Delay_On_Failed_Password_Attempt',
    DEF_FTP_INVALIDPASS_DELAY);
  Result.FTPSecurityOptions.NoReservedRangePORT :=
    AIni.ReadBool('Server', 'No_PORT_Requests_To_Ports_In_Reserved_Range',
    DEF_FTP_NO_RESERVED_PORTS);
  Result.FTPSecurityOptions.BlockAllPORTTransfers :=
    AIni.ReadBool('Server', 'Do_Not_Accept_PORT_Transfers',
    DEF_FTP_BLOCK_ALL_PORTS);
  Result.FTPSecurityOptions.DisableSYSTCommand :=
    AIni.ReadBool('Server', 'Disable_SYST_Command', DEF_FTP_DISABLE_SYST);
  Result.FTPSecurityOptions.DisableSTATCommand :=
    AIni.ReadBool('Server', 'Disable_STAT_Command', DEF_FTP_DISABLE_STAT);
  Result.FTPSecurityOptions.RequirePORTFromSameIP :=
    AIni.ReadBool('Server', 'Require_PORT_Connection_From_Same_IP_Address',
    DEF_FTP_PORT_SAME_IP);
  Result.FTPSecurityOptions.RequirePASVFromSameIP :=
    AIni.ReadBool('Server', 'Require_PASV_Connection_From_Same_IP_Address',
    DEF_FTP_PASV_SAME_IP);
  Result.FTPSecurityOptions.PermitCCC := AIni.ReadBool('Server',
    'Permit_CCC_Clear_Command_Connection_In_TLS_FTP', DEF_FTP_PERMIT_CCC);

  Result.AllowAnonymousLogin := AIni.ReadBool('Server',
    'Allow_Anonymous_FTP', false);
  Result.MLSDFacts := [mlsdFileCreationTime, mlsdFileLastAccessTime,
    mlsdWin32Attributes, mlsdPerms];
  Result.OnHostCheck := ftpsrvOnHostCheck;
  Result.SupportXAUTH := AIni.ReadBool('Server', 'SupportXAUTH', false);
  Result.OnUserLogin := ftpsrvOnLogin;
  Result.OnClientID := ftpsrvOnClient;
  Result.PathProcessing := ftppCustom;
  Result.CaseSensitive := False;
  Result.OnCustomPathProcess := ftpsrvOnPathProcess;
  Result.OnChangeDirectory := ftpsrvOnCWD;
  Result.OnMakeDirectory := ftpsrvOnMakeDirectory;
  Result.OnRemoveDirectory := ftpsrvOnRemoveDirectory;
  Result.OnListDirectory := ftpsrvOnList;
  Result.OnRenameFile := ftpsrvOnRenameFile;
  Result.OnRetrieveFile := ftpsrvOnRetrieveFile;
  Result.OnStoreFile := ftpsrvOnStoreFile;
  // OnCRCFile uses the same code as OnRetrieveFile
  if AIni.ReadBool('Server', 'Allow_File_Checksums', True) then
  begin
    Result.OnCRCFile := ftpsrvOnRetrieveFile;
  end;
  Result.OnDeleteFile := ftpsrvOnDeleteFile;
  Result.OnGetFileDate := ftpsrvOnGetFileDate;
  Result.OnFileExistCheck := ftpsrvOnFileExistCheck;
  Result.OnSetModifiedTime := ftpsrvOnSetModFileDate;
  Result.OnSetCreationTime := ftpsrvOnSetCreationFileDate;
  Result.OnSiteUTIME := ftpsrvOnSiteUTIME;
  Result.OnGetFileSize := ftpsrvOnGetFileSize;
  Result.OnMLST := ftpsrvOnMLST;
end;

function TFTPServerApp.SetupIOHandler(AIni: TIniFile)
  : TTaurusTLSServerIOHandler;
var
  LIni: TIniFile;
  LServers: TStringList;
  {$IFNDEF USE_INLINE_VAR}
  LPrivKey, LPubKey : String;
  {$ENDIF}
  LCert: TTaurusTLSX509File;
  i: Integer;
begin
  Result := TTaurusTLSServerIOHandler.Create(nil);
  Result.AutoLoad := True;
  Result.SSLOptions.MinTLSVersion := TLSv1_2;
  Result.DefaultCert.PublicKey := AIni.ReadString('Certificate',
    'CertificateFile', TPath.Combine(TDirectory.GetCurrentDirectory, 'localhost.crt'));
  Result.DefaultCert.PrivateKey := AIni.ReadString('Certificate',
    'KeyFile', TPath.Combine(TDirectory.GetCurrentDirectory, 'localhost.key'));
  Result.DefaultCert.RootKey := AIni.ReadString('Certificate',
    'RootCertFile', '');
  Result.DefaultCert.DHParamsFile := AIni.ReadString('Certificate',
    'DH_Parameters', '');
  LIni := TIniFile.Create(TPath.Combine(TDirectory.GetCurrentDirectory, 'virtual_servers.ini'));
  try
    LServers := TStringList.Create;
    try
      LIni.ReadSections(LServers);
      {$IFDEF USE_INLINE_VAR}
      var LPrivKey, LPubKey : String;
      {$ENDIF}
      for i := 0 to LServers.Count - 1 do
      begin
        LPrivKey := LIni.ReadString(LServers[i], 'KeyFile', '');
        LPubKey := LIni.ReadString(LServers[i], 'CertificateFile', '');
        if (LPrivKey <> '') and (LPubKey <> '') then
        begin
          LCert := Result.Certificates.AddX509File;
          LCert.PrivateKey := LPrivKey;
          LCert.PublicKey := LPubKey;
          LCert.RootKey := LIni.ReadString(LServers[i], 'RootCertFile', '');
          LCert.DHParamsFile := LIni.ReadString(LServers[i], 'DH_Parameters','');
        end;
      end;

    finally
      FreeAndNil(LServers);
    end;
  finally
    FreeAndNil(LIni);
  end;

  Result.OnGetPassword := ioOnGetPasswordEx;
end;

procedure TFTPServerApp.SetupAnonymousRoot(AIni: TIniFile);
var
  LDirectory: String;
  LID: String;
begin
  if not AIni.ReadBool('Server', 'Allow_Anonymous_FTP', False) then
    Exit;

  LDirectory := Trim(AIni.ReadString('Server', AnonymousRootKey, ''));
  if SameText(LDirectory, '$PublicDocuments') then
    LDirectory := TPath.GetSharedDocumentsPath
  else if LDirectory = '' then
  begin
    LDirectory := CheckedRoot(GetEnvironmentVariable('TEMP'));
    LID := TPath.GetGUIDFileName(True);
    if LID = '' then
      raise Exception.Create('Cannot generate a temporary FTP root name');
    LDirectory := TPath.Combine(LDirectory, 'TaurusFTP-' + LID);
    if TPath.Exists(LDirectory, False) then
      raise Exception.Create('Temporary FTP root already exists: ' + LDirectory);
    TDirectory.CreateDirectory(LDirectory);
    FTemporaryAnonymousRoot := LDirectory;
  end;

  FAnonymousRoot := CheckedRoot(LDirectory);
end;

constructor TFTPServerApp.Create;
var
  LIni: TIniFile;
  LIniPath: String;
begin
  inherited Create;
  LIniPath := TPath.Combine(TDirectory.GetCurrentDirectory, 'server.ini');
  if not TFile.Exists(LIniPath) then
  begin

    LIni := TIniFile.Create(LIniPath);
    try
      LIni.WriteString('Certificate', 'CertificateFile',
        TPath.Combine(TDirectory.GetCurrentDirectory, 'ssl-cert.pem'));
      LIni.WriteString('Certificate', 'KeyFile',
        TPath.Combine(TDirectory.GetCurrentDirectory, 'ssl-key.pem'));
      LIni.WriteString('Certificate', 'RootCertFile', '');
      LIni.WriteString('Certificate', 'DH_Parameters', '');
      LIni.WriteString('Certificate', 'Password', '');

      LIni.WriteInteger('Server', 'PASV_Bound_Port_Minimum', 0);
      LIni.WriteInteger('Server', 'PASV_Bound_Port_Maximum', 0);

      LIni.WriteInteger('Server', 'Password_Attempts',
        DEF_FTP_PASSWORDATTEMPTS);
      LIni.WriteInteger('Server', 'Delay_On_Failed_Password_Attempt',
        DEF_FTP_INVALIDPASS_DELAY);
      LIni.WriteBool('Server', 'No_PORT_Requests_To_Ports_In_Reserved_Range',
        DEF_FTP_NO_RESERVED_PORTS);
      LIni.WriteBool('Server', 'Do_Not_Accept_PORT_Transfers',
        DEF_FTP_BLOCK_ALL_PORTS);
      LIni.WriteBool('Server', 'Disable_SYST_Command', DEF_FTP_DISABLE_SYST);
      LIni.WriteBool('Server', 'Disable_STAT_Command', DEF_FTP_DISABLE_STAT);
      LIni.WriteBool('Server', 'Require_PORT_Connection_From_Same_IP_Address',
        DEF_FTP_PORT_SAME_IP);
      LIni.WriteBool('Server', 'Require_PASV_Connection_From_Same_IP_Address',
        DEF_FTP_PASV_SAME_IP);
      LIni.WriteBool('Server', 'Permit_CCC_Clear_Command_Connection_In_TLS_FTP',
        DEF_FTP_PERMIT_CCC);
      LIni.WriteBool('Server','Require_Client_Certificate',False);
      LIni.WriteBool('Server', 'Allow_Anonymous_FTP', false);
      LIni.WriteString('Server', AnonymousRootKey, '');
      LIni.WriteBool('Server', 'Allow_Compression', True);
      LIni.WriteBool('Server', 'Allow_File_Checksums', True);
      LIni.WriteBool('Server', 'Require_TLS', True);
      LIni.WriteBool('Server', 'SupportXAUTH', false);
      LIni.WriteBool('Server', 'Unix_Emulation', True);
      LIni.WriteBool('Server', 'ImplicitSSL', True);
    finally
      FreeAndNil(LIni);
    end;
  end;

  LIni := TIniFile.Create(LIniPath);
  try
    SetupAnonymousRoot(LIni);
    if LIni.ReadBool('Server', 'Allow_Compression', True) then
    begin
      FCompressor := TIdCompressorZLib.Create(nil);
    end
    else
    begin
      FCompressor := nil;
    end;

    // --handle explicit FTPS server.
    FFTPServExplicit := SetupDefaultFTPServer(LIni);
    FIOExplicit := SetupIOHandler(LIni);
    FFTPServExplicit.IOHandler := FIOExplicit;
    if LIni.ReadBool('Server', 'Require_TLS', True) then
    begin
      FFTPServExplicit.UseTLS := utUseRequireTLS;
    end
    else
    begin
      FFTPServExplicit.UseTLS := utUseExplicitTLS;
    end;
    if LIni.ReadBool('Server','Require_Client_Certificate',False)=True then
    begin
      FIOExplicit.SSLOptions.VerifyMode := [sslvrfPeer, sslvrfFailIfNoPeerCert];
      FIOExplicit.SSLOptions.VerifyDepth := 3;
    end;
    FFTPServExplicit.Active := True;
    WriteLn('FTP Default Data Port: ' + IntToStr(FFTPServExplicit.DefaultPort));

    // --handle implicit FTPS server.
    FFTPServImplicit := nil;
    if LIni.ReadBool('Server', 'ImplicitSSL', True) then
    begin
      FFTPServImplicit := SetupDefaultFTPServer(LIni);
      FIOImplicit := SetupIOHandler(LIni);
      FFTPServImplicit.IOHandler := FIOImplicit;
      FFTPServImplicit.DefaultPort := 990;
      FFTPServImplicit.UseTLS := utUseImplicitTLS;
      FIOImplicit.SSLOptions.VerifyMode := FIOExplicit.SSLOptions.VerifyMode;
      FIOImplicit.SSLOptions.VerifyDepth := FIOExplicit.SSLOptions.VerifyDepth;

      FFTPServImplicit.Active := True;
      WriteLn('Implicit FTPS Default Data Port: ' +
        IntToStr(FFTPServImplicit.DefaultPort));
    end;
  finally
    FreeAndNil(LIni)
  end;
end;

destructor TFTPServerApp.Destroy;
begin
  FreeAndNil(FFTPServImplicit);
  FreeAndNil(FIOImplicit);
  FreeAndNil(FFTPServExplicit);
  FreeAndNil(FIOExplicit);
  FreeAndNil(FCompressor);
  if RootExists(FTemporaryAnonymousRoot) then
    try
      TDirectory.Delete(FTemporaryAnonymousRoot, False);
    except
      on E: EInOutError do
        ; // Leave the directory in place if it is in use or contains files.
    end;
  inherited;
end;

procedure TFTPServerApp.ftpsrvOnClient(ASender: TIdFTPServerContext;
  const AID: String);
begin
  { Intentionally left blank so that the server supports the CLNT command. }
end;

procedure TFTPServerApp.ftpsrvOnPathProcess(ASender: TIdFTPServerContext;
  var VPath: TIdFTPFileName);
begin
  VPath := DOSPathToUnixPath(VPath);
  if VPath = '' then
    VPath := ASender.CurrentDir
  else if VPath[1] <> '/' then
  begin
    if ASender.CurrentDir <> '/' then
      VPath := '/' + VPath;
    VPath := ASender.CurrentDir + VPath;
  end;
end;

procedure TFTPServerApp.ftpsrvOnCWD(ASender: TIdFTPServerContext;
  var VDirectory: TIdFTPFileName);
var
  LAccess: IInterface;
  LLocalPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  LLocalPath := FTPPathToLocalPath(VDirectory, ASender);
  if not TDirectory.Exists(LLocalPath, False) then
    FileNotFound(VDirectory);

  // Indy stores the successfully validated path as the context's CurrentDir.
  VDirectory := '/' + DOSPathToUnixPath(
    LLocalPath.Substring(Length(TFTPControlContext(ASender).FRoot))).TrimLeft(['/']);
end;

procedure TFTPServerApp.ftpsrvOnDeleteFile(ASender: TIdFTPServerContext;
  const APathName: TIdFTPFileName);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;

  LPath := FTPPathToLocalPath(APathName, ASender);
  if not TFile.Exists(LPath, False) then
    FileNotFound(APathName);
  TFile.Delete(LPath);
end;

procedure TFTPServerApp.ftpsrvOnMakeDirectory(ASender: TIdFTPServerContext;
  var VDirectory: TIdFTPFileName);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;
  LPath := FTPPathToLocalPath(VDirectory, ASender, False);
  if not TDirectory.Exists(TPath.GetDirectoryName(LPath), False) then
    FileNotFound(VDirectory);
  if TPath.Exists(LPath, False) then
    raise Exception.Create('Path already exists: ' + VDirectory);
  TDirectory.CreateDirectory(LPath);
end;

procedure TFTPServerApp.ftpsrvOnRemoveDirectory(ASender: TIdFTPServerContext;
  var VDirectory: TIdFTPFileName);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;
  LPath := FTPPathToLocalPath(VDirectory, ASender, False);
  if not TDirectory.Exists(LPath, False) then
    FileNotFound(VDirectory);
  TDirectory.Delete(LPath, False);
end;

procedure TFTPServerApp.ftpsrvOnFileExistCheck(ASender: TIdFTPServerContext;
  const APathName: TIdFTPFileName; var VExist: Boolean);
var
  LAccess: IInterface;
begin
  LAccess := BeginFileAccess(ASender);
  VExist := TFile.Exists(FTPPathToLocalPath(APathName, ASender), False);
end;

procedure TFTPServerApp.ftpsrvOnGetFileDate(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; var VFileDate: TDateTime);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  LPath := FTPPathToLocalPath(AFileName, ASender);
  if TDirectory.Exists(LPath, False) then
    VFileDate := TDirectory.GetLastWriteTimeUtc(LPath)
  else if TFile.Exists(LPath, False) then
    VFileDate := TFile.GetLastWriteTimeUtc(LPath)
  else
    FileNotFound(AFileName);
end;

procedure TFTPServerApp.ftpsrvOnGetFileSize(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; var VFileSize: Int64);
var
  LAccess: IInterface;
begin
  LAccess := BeginFileAccess(ASender);
  VFileSize := TFile.GetSize(FTPPathToLocalPath(AFileName, ASender));
  if VFileSize < 0 then
    FileNotFound(AFileName);
end;

procedure TFTPServerApp.ftpsrvOnHostCheck(ASender: TIdFTPServerContext;
  const AHost: String; var VAccepted: Boolean);
begin
  VAccepted := UpperCase(AHost) = UpperCase(GStack.HostName);
  if not VAccepted then
  begin
    VAccepted := Uppercase(AHost) = 'LOCALHOST';
  end;
  if not VAccepted then
  begin
    VAccepted := GStack.LocalAddresses.IndexOf(AHost) > -1;
  end;
end;

procedure TFTPServerApp.ftpsrvOnList(ASender: TIdFTPServerContext;
  const APath: TIdFTPFileName; ADirectoryListing: TIdFTPListOutput;
  const ACmd, ASwitches: String);
var
  LAccess: IInterface;
  LPath, LEntry: String;
  LAnonymous: Boolean;
begin
  LAccess := BeginFileAccess(ASender);
  LPath := FTPPathToLocalPath(APath, ASender);
  LAnonymous := ASender.UserType = utAnonymousUser;
  if TDirectory.Exists(LPath, False) then
  begin
    for LEntry in TDirectory.GetFileSystemEntries(LPath) do
      TryAddFTPListItem(LEntry, TPath.GetFileName(LEntry), ADirectoryListing, LAnonymous);
  end
  else if not TryAddFTPListItem(LPath, TPath.GetFileName(LPath), ADirectoryListing,
    LAnonymous) then
    FileNotFound(APath);
end;

procedure TFTPServerApp.ftpsrvOnMLST(ASender: TIdFTPServerContext;
  const APath: TIdFTPFileName; ADirectoryListing: TIdFTPListOutput);
var
  LAccess: IInterface;
  LPath, LName: String;
begin
  LAccess := BeginFileAccess(ASender);
  LPath := FTPPathToLocalPath(APath, ASender);
  if LPath = TFTPControlContext(ASender).FRoot then
    LName := '/'
  else
    LName := TPath.GetFileName(LPath);
  if not TryAddFTPListItem(LPath, LName, ADirectoryListing,
    ASender.UserType = utAnonymousUser) then
    FileNotFound(APath);
end;

procedure TFTPServerApp.ftpsrvOnRenameFile(ASender: TIdFTPServerContext;
  const ARenameFromFile, ARenameToFile: TIdFTPFileName);
var
  LAccess: IInterface;
  LFrom, LTo: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
    PermissionDenied;

  LFrom := FTPPathToLocalPath(ARenameFromFile, ASender, False);
  LTo := FTPPathToLocalPath(ARenameToFile, ASender, False);
  if TDirectory.Exists(LFrom, False) or SameText(LFrom, LTo) then
  begin
    // Keep an atomic rename for directories and case-only name changes.
    if not Winapi.Windows.MoveFile(PChar(LFrom), PChar(LTo)) then
      RaiseLastOSError;
  end
  else
    TFile.Move(LFrom, LTo);
end;

procedure TFTPServerApp.ftpsrvOnRetrieveFile(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; var VStream: TStream);
var
  LAccess: IInterface;
begin
  LAccess := BeginFileAccess(ASender);
  try
    VStream := TFile.Open(FTPPathToLocalPath(AFileName, ASender),
      TFileMode.fmOpen, TFileAccess.faRead);
  except
    FileNotFound(AFileName);
  end;
end;

procedure TFTPServerApp.ftpsrvOnSetModFileDate(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; var AFileTime: TDateTime);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
    PermissionDenied;

  LPath := FTPPathToLocalPath(AFileName, ASender);
  if not TFile.Exists(LPath, False) then
    FileNotFound(AFileName);
  TFile.SetLastWriteTimeUtc(LPath, AFileTime);
end;

procedure TFTPServerApp.ftpsrvOnSiteUTIME(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; var VLastAccessTime, VLastModTime,
  VCreateDate: TDateTime; var VAUth: Boolean);
var
  LAccess: IInterface;
  LPath: String;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;
  LPath := FTPPathToLocalPath(AFileName, ASender);
  if IsZero(VLastAccessTime) then
  begin
    if TFile.Exists(LPath, False) then
    begin
      TFile.SetLastAccessTime(LPath, VLastAccessTime);
    end
    else
    begin
      FileNotFound(AFileName);
    end;
  end;
  if IsZero(VLastModTime) then
  begin
    if not SetFileLastModifiedDateTime(LPath, VLastModTime) then
    begin
      FileNotFound(AFileName);
    end;
  end;
  if IsZero(VCreateDate) then
  begin
    if not SetFileCreationDateTime(LPath, VCreateDate) then
    begin
      FileNotFound(AFileName);
    end;
  end;
end;

procedure TFTPServerApp.ftpsrvOnSetCreationFileDate
  (ASender: TIdFTPServerContext; const AFileName: TIdFTPFileName;
  var AFileTime: TDateTime);
var
  LAccess: IInterface;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;
  if not SetFileCreationDateTime(FTPPathToLocalPath(AFileName, ASender), AFileTime) then
  begin
    FileNotFound(AFileName);
  end;
end;

procedure TFTPServerApp.ftpsrvOnStoreFile(ASender: TIdFTPServerContext;
  const AFileName: TIdFTPFileName; AAppend: Boolean; var VStream: TStream);
var
  LAccess: IInterface;
begin
  LAccess := BeginFileAccess(ASender);
  if ASender.UserType = utAnonymousUser then
  begin
    PermissionDenied;
  end;
  try
    if AAppend then
    begin
      VStream := TFile.Open(FTPPathToLocalPath(AFileName, ASender),
        TFileMode.fmOpen, TFileAccess.faReadWrite);
      VStream.Seek(0, soFromEnd);
    end
    else
    begin
      VStream := TFile.Create(FTPPathToLocalPath(AFileName, ASender));
    end;
  except
    raise Exception.Create('Can not upload ' + AFileName);
  end;
end;

procedure TFTPServerApp.ioOnGetPasswordEx(ASender: TObject;
  var VPassword: String; const AIsWrite: Boolean; var VOk: Boolean);
var
  LIni: TIniFile;
begin
  LIni := TIniFile.Create(TPath.Combine(TDirectory.GetCurrentDirectory, 'server.ini'));
  try
    VPassword := LIni.ReadString('Certificate', 'Password', 'testinfg');
    VOk := True;
  finally
    FreeAndNil(LIni);
  end;
end;

procedure TFTPServerApp.ftpsrvOnLogin(ASender: TIdFTPServerContext;
  const AUsername, APassword: string; var AAuthenticated: Boolean);
var
  LContext: TFTPControlContext;
  LToken: THandle;
  LAccess: IInterface;
  LDocuments: array[0..MAX_PATH - 1] of Char;
begin
  AAuthenticated := False;
  LContext := ASender as TFTPControlContext;
  LContext.ClearLogin;
  if ASender.UserType <> utNormalUser then
    Exit;
  if not LogonUser(PChar(AUsername), nil, PChar(APassword),
    LOGON32_LOGON_INTERACTIVE, LOGON32_PROVIDER_DEFAULT, LToken) then
    Exit;
  try
    LAccess := TFTPImpersonation.Create(LToken);
    try
      if SHGetFolderPath(0, CSIDL_PERSONAL, LToken, SHGFP_TYPE_CURRENT,
        @LDocuments[0]) <> S_OK then
        Exit;
      LContext.FRoot := CheckedRoot(PChar(@LDocuments[0]));
      LContext.FToken := LToken;
      LToken := 0;
      AAuthenticated := True;
    finally
      LAccess := nil;
    end;
  finally
    if LToken <> 0 then
      CloseHandle(LToken);
  end;
end;

procedure TFTPServerApp.ftpsrvAfterLogin(ASender: TIdFTPServerContext);
var
  LContext: TFTPControlContext;
begin
  LContext := ASender as TFTPControlContext;
  if ASender.UserType = utAnonymousUser then
  begin
    LContext.ClearLogin;
    if not RootExists(FAnonymousRoot) then
    begin
      ASender.Authenticated := False;
      FileNotFound('/');
    end;
    LContext.FRoot := FAnonymousRoot;
  end;
  ASender.CurrentDir := '/';
  ASender.RNFR := '';
  ASender.RESTPos := 0;
end;

begin
  try
    app := TFTPServerApp.Create;
    try
      try
        WriteLn( GetOpenSSLLoader.Version );
        WriteLn('FTP Server App');
      except
        on E: Exception do
          WriteLn(E.ClassName, ': ', E.Message);
      end;
      ReadLn;
    finally
      FreeAndNil(app);
    end;
  except
    on E: Exception do
    begin
      WriteLn(E.ClassName, ': ', E.Message);
      ReadLn;
    end;
  end;
end.
