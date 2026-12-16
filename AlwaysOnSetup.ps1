#Requires -RunAsAdministrator
<#PSScriptInfo
.VERSION 1.3.21
.GUID 3b8e5f2a-6c41-4d7e-9a53-1f0d8c2e7b64
.AUTHOR Uwe Janke
.COMPANYNAME dtcSoftware
.COPYRIGHT (c) 2026 Uwe Janke. MIT License.
.TAGS SQLServer AlwaysOn AvailabilityGroup WSFC HADR DBA WinForms
.LICENSEURI https://github.com/JankeUwe/AlwaysOnSetup/blob/main/LICENSE
.PROJECTURI https://github.com/JankeUwe/AlwaysOnSetup
.RELEASENOTES https://github.com/JankeUwe/AlwaysOnSetup/blob/main/CHANGELOG.md
#>

<#
.SYNOPSIS
    SQL Server AlwaysOn Availability Group Setup Tool
.DESCRIPTION
    WinForms-Anwendung zum vollautomatischen Konfigurieren von SQL Server AlwaysOn
    Availability Groups auf einem bestehenden Windows Server Failover Cluster (max. 3 Nodes).
    Liest Cluster- und SQL-Informationen automatisch ein, zeigt diese im PropertyGrid an
    und führt nach Bestätigung alle Konfigurationsschritte durch.

    Verbindungsstrategie:
      - Windows-Auth wird auf allen Nodes getestet; zu entfernten Nodes muss die
        Anmeldung per KERBEROS laufen (sys.dm_exec_connections.auth_scheme).
      - Nur NTLM (fehlende SPNs) oder Setup-Authentifizierung 'SQL-Login': das Script
        legt per Windows-Auth selbst ein temporäres sysadmin-SQL-Login an (PBM-Policy
        dabei deaktiviert) und führt alle Schritte damit aus.
      - Node per Windows-Auth gar nicht erreichbar: T-SQL-Block zur manuellen
        Ausführung, dann "Weiter"-Button.
      - Das temporäre Login wird nach Abschluss automatisch entfernt.

    EMPFEHLUNG: SPNs vor dem Setup setzen – spart den manuellen Schritt!
    Siehe Schritt 10 (SPN-Prüfung) für die benötigten setspn-Befehle.

.NOTES
    Version  : 1.0.0
    Datum    : 2026-04-27
    Autor    : DBA-Team
    Getestet : Windows Server 2022, SQL Server 2022

    Voraussetzungen:
      - Windows Server 2022 oder neuer
      - SQL Server 2022 oder neuer (Enterprise/Standard)
      - Bestehender Windows Server Failover Cluster (WSFC)
      - Ausführung als lokaler Administrator auf einem Cluster-Node
      - PowerShell 5.1 oder neuer
      - Netzwerkzugang zu allen Cluster-Nodes

    Module (werden automatisch geladen/installiert):
      - FailoverClusters (RSAT-Clustering-PowerShell)
      - dbaTools >= 2.0 (Konfiguration per Invoke-DbaQuery / Connect-DbaInstance,
        AG-Sync-Job per Copy-DbaLogin / Copy-DbaAgentJob / Copy-DbaLinkedServer)

    Changelog:
      1.0.0  2026-04-27  Erstveröffentlichung
               - Automatisches Einlesen von Cluster- und SQL-Informationen
               - PropertyGrid zur Konfiguration der AG-Parameter
               - Automatische Kerberos/SQL-Auth-Erkennung mit Fallback
               - WSFC-Gruppe Cleanup bei verwaisten Einträgen
               - SPN-Prüfung und AD-Team Anforderungsdatei
               - Cluster-Settings Sicherung vor jeder Änderung
               - Backup-Präferenz (Primary/Secondary/PreferSecondary/None)
               - Minimaler dbaTools-Einsatz (nur Invoke-DbaQuery, Connect-DbaInstance)
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Script-Version (für Log-Ausgabe)
# ---------------------------------------------------------------------------
$script:Version = '1.3.21'

# ---------------------------------------------------------------------------
# Assemblies laden
# ---------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.DirectoryServices
Add-Type -AssemblyName System.DirectoryServices.AccountManagement

[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------------------
# Sprache und String-Tabelle
# ---------------------------------------------------------------------------
$script:CurrentLang = 'DE'

$script:LangStrings = @{
    DE = @{
        # Form and Window Titles
        'FormTitle'                          = 'SQL Server AlwaysOn Setup Tool'
        'TabConfig'                          = 'Konfiguration'

        # Toolbar Buttons
        'BtnReload'                          = '🔄  Neu einlesen'
        'BtnReloadTooltip'                   = 'Cluster- und SQL-Informationen erneut einlesen'
        'BtnValidate'                        = '✔  Konto prüfen'
        'BtnValidateTooltip'                 = 'Service-Konto gegen Active Directory prüfen'

        # Panel Labels
        'LblConfig'                          = 'AlwaysOn-Konfiguration'
        'LblLog'                             = 'Protokoll'

        # Main Buttons
        'BtnOK'                              = 'OK  –  Konfiguration starten'
        'BtnClose'                           = 'Schließen'
        'BtnContinue'                        = '▶  Weiter'
        'BtnCopySql'                         = 'Login-T-SQL kopieren'
        'InfoSqlCopied'                      = '  T-SQL für das Setup-Login liegt in der Zwischenablage (Login: {0}).'
        'WarnSqlCopyFailed'                  = '  T-SQL konnte nicht in die Zwischenablage kopiert werden: {0}'
        'BtnClearLog'                        = 'Protokoll leeren'
        'BtnSaveLog'                         = '💾 Protokoll speichern'
        'SaveDialogFilter'                   = 'RTF-Dokument (*.rtf)|*.rtf|Textdatei (*.txt)|*.txt|Alle Dateien (*.*)|*.*'
        'SaveDialogFileName'                 = 'AlwaysOnSetup_{0}.rtf'
        'AppVersion'                         = 'AlwaysOnSetup Version {0}'

        # Status Messages
        'StatusReady'                        = 'Bereit.'
        'StatusReadingCluster'               = 'Lese Cluster-Informationen ...'
        'StatusEntering'                     = 'Eingelesen: {0}  –  OK'
        'StatusReadError'                    = 'Fehler beim Einlesen – Details im Protokoll.'
        'StatusADCheck'                      = 'AD-Prüfung: {0} ...'
        'StatusAccountValid'                 = 'Konto ''{0}'' ist gültig.'
        'StatusAccountNotFound'              = 'Konto ''{0}'' NICHT gefunden.'
        'StatusManualLoginRequired'          = 'Bitte SQL-Login anlegen und dann "Weiter" klicken.'
        'StatusVerifying'                    = 'Verbindung wird geprüft ...'
        'StatusSQLAuthFailed'                = 'SQL-Login nicht auf allen Nodes erreichbar – bitte prüfen.'
        'StatusConfigRunning'                = 'Konfiguration läuft ...'
        'StatusServiceAccountChanged'        = 'Service-Konto geändert – bitte AD-Prüfung ausführen.'
        'StatusRestartRequired'              = 'Session-Neustart erforderlich!'
        'StatusModuleError'                  = 'FEHLER: Erforderliche Module nicht verfügbar – Details im Protokoll.'

        # Section Headers (Write-RtfSection)
        'SectionModuleReqs'                  = 'Modul-Voraussetzungen'
        'SectionClusterSQL'                  = 'Cluster- und SQL-Informationen einlesen'
        'SectionManualAction'                = 'Manuelle Aktion erforderlich: SQL-Login anlegen'
        'SectionMixedMode'                   = 'Mixed-Mode Authentifizierung prüfen'
        'SectionStep1'                       = 'Schritt 1: SQL-Service-Konto prüfen'
        'SectionStep2'                       = 'Schritt 2: HADR auf allen Nodes aktivieren'
        'SectionStep3'                       = 'Schritt 3: Endpoint ''HADR_Endpoint'' (Port {0}) konfigurieren'
        'SectionStep4'                       = 'Schritt 4: Endpoint CONNECT-Berechtigung setzen'
        'SectionStep5'                       = 'Schritt 5: Testdatenbank ''{0}'' erstellen'
        'SectionStep6'                       = 'Schritt 6: Availability Group ''{0}'' erstellen'
        'SectionStep7'                       = 'Schritt 7: AG-Listener ''{}'' konfigurieren'
        'SectionStep8'                       = 'Schritt 8: AG-Sync Job anlegen'
        'SectionStep9'                       = 'Schritt 9: Konfiguration abgeschlossen – Status'
        'SectionStep10'                      = 'Schritt 10: SPN-Prüfung'
        'SectionSPNCommands'                 = 'SPN-Befehle – Ausführung durch AD-Team erforderlich'
        'SectionCleanup'                     = 'Cleanup: Temporäres SQL-Login entfernen'

        # Info Messages
        'InfoAlreadyLoaded'                  = '[{0}] Bereits geladen (v{1}) – kein Nachladen.'
        'InfoImportSuccess'                  = '[{0}] Import erfolgreich (v{1}).'
        'InfoImportFailed'                   = '[{0}] Import fehlgeschlagen: {0}'
        'InfoNotFound'                       = '[{0}] Nicht gefunden – Installation wird gestartet ...'
        'InfoInstallSuccess'                 = '[{0}] Installation und Import erfolgreich (v{1}).'
        'InfoInstallFailed'                  = '[{0}] FEHLER bei Installation: {0}'
        'InfoFailoverClusterFound'           = '[FailoverClusters] Import erfolgreich.'
        'InfoFailoverClusterRSAT'            = '[FailoverClusters] RSAT-Feature installiert und Modul geladen.'
        'InfoINILoaded'                      = 'INI geladen: {0}'
        'InfoClusterFound'                   = 'Cluster gefunden: {0}'
        'InfoNodes'                          = 'Nodes: {0}'
        'InfoListenerPort'                   = '  Listener-Port aus ProbePort gelesen: {0}'
        'InfoListenerPortNetRes'             = '  Listener-Port aus Netzwerkname-Ressource gelesen: {0}'
        'InfoListenerInfo'                   = 'Listener-Name: {0}  |  IP: {1}  |  Port: {2}'
        'InfoNodeService'                    = '{0}  –  Dienst: {1}  |  Konto: {2}  |  AlwaysOn: {3}'
        'InfoClusterGroups'                  = 'Cluster-Rollen: {0}'
        'InfoReadComplete'                   = 'Einlesen abgeschlossen.'
        'InfoWindowsAuthOK'                  = '  Windows-Auth ''{0}'': OK'
        'InfoAuthSuccess'                    = 'Authentifizierung: Windows-Auth (Kerberos) auf allen Nodes OK'
        'InfoAccountFound'                   = 'Konto gefunden: {0}  ({1})'
        'InfoADCheckFor'                     = 'AD-Prüfung für Konto ''{0}'' ...'
        'InfoServicesChanged'                = '  {0}: Konto wird von ''{1}'' auf ''{2}'' geändert ...'
        'InfoServiceUpdated'                 = '  {0}: Service-Konto erfolgreich aktualisiert.'
        'InfoHADRActivating'                 = '  {0}: HADR wird aktiviert ...'
        'InfoSQLReady'                       = '  {0}: Warte auf SQL Server Bereitschaft ...'
        'InfoHADRActive'                     = '  {0}: HADR aktiviert – SQL Server bereit.'
        'InfoHADRAlreadyActive'              = '  {0}: HADR bereits aktiv – übersprungen.'
        'InfoEndpointCreating'               = '  {0}: Endpoint wird erstellt ...'
        'InfoEndpointExists'                 = '  {0}: Endpoint bereits vorhanden – übersprungen.'
        'InfoLoginCreating'                  = '  {0}: Login ''{1}'' wird angelegt ...'
        'InfoLoginExists'                    = '  {0}: Login ''{1}'' bereits vorhanden – übersprungen.'
        'InfoDomainUserLogin'                = '  {0}: Login angelegt (DOMAIN\User).'
        'InfoUPNFormat'                      = '  {0}: Versuche UPN-Format ''{1}'' ...'
        'InfoUPNLoginSuccess'                = '  {0}: Login angelegt (UPN-Format).'
        'InfoCertAuthSetup'                  = '  {0}: Endpoint wird auf Zertifikat-Authentifizierung umgestellt ...'
        'InfoConnectGranted'                 = '  {0}: CONNECT-Berechtigung gesetzt für ''{1}''.'
        'InfoDatabaseCreating'               = '  Datenbank wird angelegt ...'
        'InfoDatabaseExists'                 = '  Datenbank ''{0}'' bereits vorhanden.'
        'InfoRecoveryFull'                   = '  Recovery-Modell wird auf FULL gesetzt ...'
        'InfoRecoveryFullSet'                = '  Recovery-Modell: FULL'
        'InfoBackupCreating'                 = '  Initiales Full-Backup wird erstellt ...'
        'InfoBackupSuccess'                  = '  Backup erfolgreich: {0}'
        'InfoAGCreating'                     = '  AG wird per T-SQL angelegt ...'
        'InfoSecondaryJoining'               = '  {0}: AG beitreten ...'
        'InfoFailoverModeSet'                = '  {0}: Failover-Modus auf ''{1}'' setzen ...'
        'InfoListenerCreating'               = '  Listener wird angelegt ...'
        'InfoListenerNotVisible'             = '  AG noch nicht sichtbar – warte 10s (Versuch {0}/6) ...'
        'InfoJobName'                        = '  Job-Name: ''{0}''{1}'
        'InfoJobUpdate'                      = '  {0}: Job ''{1}'' bereits vorhanden – wird aktualisiert.'
        'InfoJobSuccess'                     = '  {0}: Job ''{1}'' angelegt (täglich 02:00).'
        'InfoSPNCheck'                       = '  Prüfe SPNs für Konto: {0}'
        'InfoSPNFound'                       = '  Gefundene MSSQLSvc-SPNs: {0}'
        'InfoSPNOK'                          = '  OK  {0}'
        'InfoAllSPNsValid'                   = '  Alle erwarteten SPNs sind registriert – kein SSPI-Problem zu erwarten.'
        'InfoTempLoginRemoving'              = '  Temporäres Login ''{0}'' wird entfernt ...'
        'InfoLogfileSaved'                   = 'Logfile gespeichert: {0}'
        'InfoClusterSettingsSaved'           = 'Cluster-Settings gesichert: {0}'
        'InfoADRequestSaved'                 = '  AD-Team Anforderungsdatei gespeichert: {0}'
        'InfoModuleVersion'                  = '{0} v{1}  – OK'
        'InfoProcessing'                     = 'Dieser Node ({0}) ist nicht Primary ({1}) - kein Sync nötig.'
        'InfoSyncTo'                         = 'Sync von {0} nach {1} ...'
        'InfoMixedModeActive'                = '  {0}: Mixed-Mode bereits aktiv (LoginMode=2) – OK.'
        'InfoMixedModeActivating'            = '  {0}: Dienst-Neustart (Mixed-Mode Aktivierung) ...'
        'InfoMixedModeActivated'             = '  {0}: Mixed-Mode aktiviert, SQL Server bereit.'
        'InfoCertCreating'                   = '  {0}: Erstelle Zertifikat ''{1}'' ...'
        'InfoCertCreated'                    = '  {0}: Zertifikat erstellt und exportiert nach ''{1}''.'
        'InfoCertAuthConfigured'             = '  {0}: Endpoint auf Zertifikat-Auth umgestellt.'
        'InfoCertImported'                   = '  {0}: Zertifikat von ''{1}'' importiert, CONNECT gesetzt.'
        'InfoCertAuthComplete'               = '  Zertifikat-basierte Endpoint-Authentifizierung auf allen Nodes konfiguriert.'
        'InfoConfigStarting'                 = 'Konfiguration startet  –  Primary: {0}'
        'InfoLoginOnAllNodes'                = '  Bitte auf ALLEN Nodes folgendes T-SQL als sysadmin ausführen:'
        'InfoLoginManually'                  = '  (z.B. per SSMS lokal auf dem jeweiligen Node oder per RDP)'
        'InfoLoginContinueAfter'             = '  Nach Ausführung auf allen Nodes: Klick auf ''Weiter'' um fortzufahren.'
        'InfoLoginCredentials'               = '  Login: {0}   Passwort: {1}'
        'InfoUnableToCreate'                 = '  Weder Install-WindowsFeature noch Add-WindowsCapability verfügbar.'
        'InfoAGStatusOK'                     = 'AG ''{0}''  |  Sync: {1}  |  Primary: {2}'
        'InfoReplicaStatus'                  = '  Replica: {0}  |  Rolle: {1}  |  Sync: {2}'
        'InfoFinished'                       = 'Fertig.'
        'InfoSQLAuthSuccess'                 = '  SQL-Auth ''{0}'': OK'
        'InfoSQLAuthOnAllSuccess'            = '  SQL-Auth auf allen Nodes erfolgreich – Konfiguration wird fortgesetzt.'
        'InfoNodesToChange'                  = '  Folgende Nodes sind per Windows-Auth (Kerberos) nicht erreichbar:'
        'InfoEmptyLine'                      = ''
        'InfoUPNConverted'                   = '  UPN ''{0}'' konvertiert: ''{1}'' (NetBIOS: {2})'
        'InfoNoAccountChange'                = '  Service-Konto ''{0}'' entspricht dem bereits eingetragenen Konto – kein Update erforderlich.'
        'InfoDomainUserNotResolvable'        = '  {0}: DOMAIN\User nicht auflösbar (''{1}'')'
        'InfoUPNNotResolvable'               = '  {0}: UPN-Format ebenfalls nicht auflösbar – Cross-Domain AD-Lookup schlägt fehl.'
        'InfoRegistryCleanupSuccess'         = '  Registry HadrAgNameToldMap auf ''{0}'' bereinigt.'
        'InfoAgStatus'                       = 'AG ''{0}'' auf Primary angelegt.'
        'InfoSecondarySynced'                = '  {0}: Beigetreten, Autoseed genehmigt.'
        'InfoListenerExists'                 = '  Listener bereits vorhanden – übersprungen.'

        # Warning Messages
        'WarnClusterNotReachable'            = 'Cluster nicht erreichbar: {0}'
        'WarnNodesReadFailed'                = 'Nodes konnten nicht gelesen werden: {0}'
        'WarnListenerIncomplete'             = 'Listener-Informationen unvollständig: {0}'
        'WarnListenerPortFallback'           = '  Listener-Port nicht im Cluster hinterlegt – Fallback: {0}'
        'WarnNoSQLService'                   = '{0}: Kein SQL-Engine-Dienst gefunden'
        'WarnSQLInfoReadFailed'              = '{0}: SQL-Info nicht lesbar – {0}'
        'WarnClusterSettingsFailed'          = 'Cluster-Settings konnten nicht gesichert werden: {0}'
        'WarnListenerListFailed'             = 'Listener-Informationen unvollständig: {0}'
        'WarnNetBIOSUnresolvable'            = '  NetBIOS-Name nicht ermittelbar – Fallback: ''{0}'' (aus UPN-Suffix, möglicherweise falsch)'
        'WarnMixedModeNotActive'             = '  {0}: Mixed-Mode nicht aktiv (LoginMode={1}) – wird aktiviert ...'
        'WarnMixedModeCheckFailed'           = '  {0}: Mixed-Mode-Prüfung fehlgeschlagen – {0}'
        'WarnMixedModeManual'                = '  {0}: Bitte Mixed-Mode manuell aktivieren: Server Properties → Security → SQL Server and Windows Authentication mode'
        'WarnNoServiceAccount'               = '  Kein Service-Konto angegeben – Schritt übersprungen.'
        'WarnPasswordMissing'                = '  Neues Konto ''{0}'' angegeben, aber kein Passwort – Schritt übersprungen.'
        'WarnOrphanedGroup'                  = '  Verwaiste WSFC-Gruppe ''{0}'' gefunden – wird bereinigt ...'
        'WarnGroupCleanupFailed'             = '  WSFC-Gruppe konnte nicht gelöscht werden: {0}'
        'WarnRegistryCleanupFailed'          = '  Registry auf ''{0}'' nicht bereinigt: {0}'
        'WarnAGExists'                       = '  AG ''{0}'' bereits vorhanden – Schritt übersprungen.'
        'WarnModifyReplicaFailed'            = '  {0}: MODIFY REPLICA fehlgeschlagen (nicht kritisch) – {0}'
        'WarnModifyReplicaError'             = '  {0}: MODIFY REPLICA Fehler (nicht kritisch) – {0}'
        'WarnListenerIPMissing'              = '  Listener-IP oder -Port fehlen – übersprungen.'
        'WarnAGNotVisible'                   = '  AG nach 60s noch nicht sichtbar – Listener-Schritt übersprungen.'
        'WarnStatusQueryFailed'              = 'Status-Abfrage fehlgeschlagen – {0}'
        'WarnSecondsNotSpelling'             = '  {0}: AG beitreten ...'
        'WarnNoServiceAccountKnown'          = '  Kein Dienstkonto bekannt – SPN-Prüfung übersprungen.'
        'WarnSPNMissing'                     = '  FEHLT  {0}'
        'WarnSPNCount'                       = '  {0} SPN(s) fehlen. Ohne korrekte SPNs schlägt die'
        'WarnSPNAuth'                        = '  Windows-Authentifizierung mit SSPI-Kontextfehler fehl.'
        'WarnAdTeamExecution'                = '  Folgende Befehle müssen durch einen Domänen-Admin ausgeführt werden:'
        'WarnAGSeeding'                      = 'AG-Status noch nicht abfragbar – Seeding läuft möglicherweise noch.'
        'WarnConfirmPassword'                = "Das Service-Konto wurde auf ''{0}'' geändert,`naber es wurde kein Passwort eingegeben. Trotzdem fortfahren?"
        'WarnLoginRemovedFailed'             = '    ''{0}'': Login konnte nicht entfernt werden – bitte manuell prüfen: {0}'
        'WarnModuleRestartNeeded'            = 'Ein oder mehrere Module wurden neu installiert.`nDie aktuelle PowerShell-Session muss neu gestartet werden,`ndamit alle Module korrekt geladen werden.`n`nBitte das Skript nach dem Neustart erneut ausführen.'
        'WarnAccountValidationFailed'        = 'Service-Konto geändert auf ''{0}'' – AD-Prüfung empfohlen.'
        'WarnNodesToImprovement'             = '  Folgende Nodes sind per Windows-Auth (Kerberos) nicht erreichbar:'
        'WarnWindowsAuthFailed'              = '  Windows-Auth ''{0}'': fehlgeschlagen – {0}'
        'WarnSecondarySecondJoin'            = '  {0}: Beitritt fehlgeschlagen – {0}'
        'WarnSQLAuthFailedNode'              = '  SQL-Auth ''{0}'': fehlgeschlagen – {0}'
        'WarnLoginRetry'                     = '  Bitte Login prüfen und erneut auf ''Weiter'' klicken.'
        'WarnSetupComplete'                  = 'Nach Ausführung auf allen Nodes: Klick auf ''Weiter'' um fortzufahren.'
        'WarnLognotWritable'                 = 'Logfile konnte nicht geschrieben werden: {0}'

        # Error Messages
        'ErrorClusterUnreachable'            = 'Cluster nicht erreichbar: {0}'
        'ErrorAccountNotInAD'                = 'Konto nicht im AD gefunden.'
        'ErrorADCheckFailed'                 = 'AD-Prüfung fehlgeschlagen: {0}'
        'ErrorWMIChange'                     = '  {0}: WMI Change() ReturnValue={1}'
        'ErrorAccountUpdateFailed'           = '  {0}: Fehler beim Konto-Update – {0}'
        'ErrorHADRFailed'                    = '  {0}: HADR-Aktivierung fehlgeschlagen – {0}'
        'ErrorSQLNotReady'                   = '  {0}: SQL Server nach 2 Minuten noch nicht erreichbar.'
        'ErrorEndpointFailed'                = '  {0}: Endpoint-Fehler – {0}'
        'ErrorStep4Failed'                   = '  {0}: Fehler in Schritt 4 – {0}'
        'ErrorDatabaseFailed'                = '  Datenbankvorb. fehlgeschlagen – {0}'
        'ErrorAGCreationFailed'              = '  AG-Erstellung fehlgeschlagen – {0}'
        'ErrorListenerFailed'                = '  Listener-Konfiguration fehlgeschlagen – {0}'
        'ErrorJobFailed'                     = '  AG-Sync Job fehlgeschlagen – {0}'
        'ErrorJobCreationFailed'             = '  {0}: Job-Anlage fehlgeschlagen – {0}'
        'ErrorSPNCheckFailed'                = '  SPN-Prüfung fehlgeschlagen: {0}'
        'ErrorADTeamFileFailed'              = '  AD-Team Datei konnte nicht geschrieben werden: {0}'
        'ErrorCertAuthFailed'                = '  {0}: Zertifikat-Setup fehlgeschlagen – {0}'
        'ErrorManualRequired'                = '  MANUELL ERFORDERLICH: CREATE LOGIN + GRANT CONNECT ON ENDPOINT durch AD-Team'
        'ErrorConfigStep1'                   = '  {0}: Fehler beim Konto-Update – {0}'
        'ErrorStep4General'                  = '  {0}: Fehler in Schritt 4 – {0}'
        'ErrorListenerCreationFailed'        = '  Listener-Anlage fehlgeschlagen: {0}'

        # Dialog/MessageBox Titles
        'MsgTitleAccountCheck'               = 'Konto prüfen'
        'MsgTitleError'                      = 'Fehler'
        'MsgTitleConfirm'                    = 'Bestätigung'
        'MsgTitleADCheck'                    = 'AD-Prüfung'
        'MsgTitlePasswordMissing'            = 'Passwort fehlt'
        'MsgTitleModuleInstallFailed'        = 'Modul-Installation fehlgeschlagen'
        'MsgTitleRestartRequired'            = 'Neustart erforderlich'

        # Dialog/MessageBox Content
        'MsgNoAccount'                       = 'Bitte zuerst ein Service-Konto im PropertyGrid eingeben.'
        'MsgAccountFound'                    = "Konto gefunden:`nAnzeigename: {0}`nUPN: {1}"
        'MsgAccountNotFound'                 = "Konto nicht gefunden:`n{0}"
        'MsgAGNameRequired'                  = 'Bitte einen AG-Namen eingeben.'
        'MsgListenerNameRequired'            = 'Bitte einen Listener-Namen eingeben. Keine Cluster-Rolle gefunden - manuell eintragen!'
        'MsgListenerIPRequired'              = 'Bitte eine gueltige Listener-IP (IPv4) eingeben. Keine Cluster-Rolle gefunden - manuell eintragen!'
        'MsgListenerPortInvalid'             = 'Listener-Port muss zwischen 1 und 65535 liegen.'
        'MsgListenerIsClusterName'           = 'Listener-Name darf nicht der Cluster-Name sein. Bitte eigenen Listener-Namen und eine freie IP eintragen.'
        'MsgListenerSubnetInvalid'           = 'Bitte eine gueltige Subnetzmaske eingeben (z.B. 255.255.255.0).'
        'MsgPreflightFailed'                 = "Die Vorabprüfung hat Probleme gefunden. Das Setup wurde NICHT gestartet, es wurde nichts geändert.`r`n`r`n{0}"
        'MsgTitlePreflight'                  = 'AlwaysOnSetup – Vorabprüfung'
        'BtnReset'                           = 'Zuruecksetzen'
        'BtnResetTooltip'                    = 'AG-Name und Listener-Daten auf erkannte Werte zuruecksetzen'
        'InfoResetDone'                      = 'AG-Name und Listener-Daten zurueckgesetzt.'
        'InfoIPCheckOK'                      = 'IP-Adresse {0} aufgeloest: {1}'
        'WarnIPCheckFail'                    = 'IP-Adresse {0} konnte nicht aufgeloest werden - bitte pruefen!'
        'MsgConfigStarting'                  = "AlwaysOn-Konfiguration wird gestartet:`n`n" +
                                              "  AG-Name    : {0}`n" +
                                              "  Primary    : {1}`n" +
                                              "  Endpoint   : Port {2}`n" +
                                              "  Failover   : {3}`n" +
                                              "  Datenbank  : {4}`n" +
                                              "{5}`n`n" +
                                              'Jetzt ausführen?'
        'MsgAccountChangeInfo'               = '  Konto      : ÄNDERUNG  ''{0}''  →  ''{1}'''
        'MsgAccountNoChange'                 = '  Konto      : unverändert ({0})'
    }

    EN = @{
        # Form and Window Titles
        'FormTitle'                          = 'SQL Server AlwaysOn Setup Tool'
        'TabConfig'                          = 'Configuration'

        # Toolbar Buttons
        'BtnReload'                          = '🔄  Reload'
        'BtnReloadTooltip'                   = 'Re-read cluster and SQL information'
        'BtnValidate'                        = '✔  Validate Account'
        'BtnValidateTooltip'                 = 'Validate service account against Active Directory'

        # Panel Labels
        'LblConfig'                          = 'AlwaysOn Configuration'
        'LblLog'                             = 'Log'

        # Main Buttons
        'BtnOK'                              = 'OK  –  Start Configuration'
        'BtnClose'                           = 'Close'
        'BtnContinue'                        = '▶  Continue'
        'BtnCopySql'                         = 'Copy login T-SQL'
        'InfoSqlCopied'                      = '  T-SQL for the setup login copied to the clipboard (login: {0}).'
        'WarnSqlCopyFailed'                  = '  T-SQL could not be copied to the clipboard: {0}'
        'BtnClearLog'                        = 'Clear Log'
        'BtnSaveLog'                         = '💾 Save Log'
        'SaveDialogFilter'                   = 'RTF document (*.rtf)|*.rtf|Text file (*.txt)|*.txt|All files (*.*)|*.*'
        'SaveDialogFileName'                 = 'AlwaysOnSetup_{0}.rtf'
        'AppVersion'                         = 'AlwaysOnSetup version {0}'

        # Status Messages
        'StatusReady'                        = 'Ready.'
        'StatusReadingCluster'               = 'Reading cluster information ...'
        'StatusEntering'                     = 'Read: {0}  –  OK'
        'StatusReadError'                    = 'Error reading configuration – see log for details.'
        'StatusADCheck'                      = 'AD check: {0} ...'
        'StatusAccountValid'                 = 'Account ''{0}'' is valid.'
        'StatusAccountNotFound'              = 'Account ''{0}'' NOT found.'
        'StatusManualLoginRequired'          = 'Please create SQL login and then click "Continue".'
        'StatusVerifying'                    = 'Verifying connection ...'
        'StatusSQLAuthFailed'                = 'SQL login not accessible on all nodes – please check.'
        'StatusConfigRunning'                = 'Configuration running ...'
        'StatusServiceAccountChanged'        = 'Service account changed – AD validation recommended.'
        'StatusRestartRequired'              = 'Session restart required!'
        'StatusModuleError'                  = 'ERROR: Required modules unavailable – see log for details.'

        # Section Headers (Write-RtfSection)
        'SectionModuleReqs'                  = 'Module Requirements'
        'SectionClusterSQL'                  = 'Reading cluster and SQL information'
        'SectionManualAction'                = 'Manual action required: Create SQL login'
        'SectionMixedMode'                   = 'Checking Mixed-Mode authentication'
        'SectionStep1'                       = 'Step 1: Validate SQL service account'
        'SectionStep2'                       = 'Step 2: Activate HADR on all nodes'
        'SectionStep3'                       = 'Step 3: Configure endpoint ''HADR_Endpoint'' (Port {0})'
        'SectionStep4'                       = 'Step 4: Set endpoint CONNECT permission'
        'SectionStep5'                       = 'Step 5: Create test database ''{0}'''
        'SectionStep6'                       = 'Step 6: Create Availability Group ''{0}'''
        'SectionStep7'                       = 'Step 7: Configure AG listener ''{}'''
        'SectionStep8'                       = 'Step 8: Create AG sync job'
        'SectionStep9'                       = 'Step 9: Configuration complete – Status'
        'SectionStep10'                      = 'Step 10: SPN validation'
        'SectionSPNCommands'                 = 'SPN commands – execution required by AD team'
        'SectionCleanup'                     = 'Cleanup: Remove temporary SQL login'

        # Info Messages
        'InfoAlreadyLoaded'                  = '[{0}] Already loaded (v{1}) – no reload.'
        'InfoImportSuccess'                  = '[{0}] Import successful (v{1}).'
        'InfoImportFailed'                   = '[{0}] Import failed: {0}'
        'InfoNotFound'                       = '[{0}] Not found – starting installation ...'
        'InfoInstallSuccess'                 = '[{0}] Installation and import successful (v{1}).'
        'InfoInstallFailed'                  = '[{0}] ERROR during installation: {0}'
        'InfoFailoverClusterFound'           = '[FailoverClusters] Import successful.'
        'InfoFailoverClusterRSAT'            = '[FailoverClusters] RSAT feature installed and module loaded.'
        'InfoINILoaded'                      = 'INI loaded: {0}'
        'InfoClusterFound'                   = 'Cluster found: {0}'
        'InfoNodes'                          = 'Nodes: {0}'
        'InfoListenerPort'                   = '  Listener port from ProbePort: {0}'
        'InfoListenerPortNetRes'             = '  Listener port from network name resource: {0}'
        'InfoListenerInfo'                   = 'Listener name: {0}  |  IP: {1}  |  Port: {2}'
        'InfoNodeService'                    = '{0}  –  Service: {1}  |  Account: {2}  |  AlwaysOn: {3}'
        'InfoClusterGroups'                  = 'Cluster roles: {0}'
        'InfoReadComplete'                   = 'Read complete.'
        'InfoWindowsAuthOK'                  = '  Windows auth ''{0}'': OK'
        'InfoAuthSuccess'                    = 'Authentication: Windows auth (Kerberos) on all nodes OK'
        'InfoAccountFound'                   = 'Account found: {0}  ({1})'
        'InfoADCheckFor'                     = 'AD check for account ''{0}'' ...'
        'InfoServicesChanged'                = '  {0}: Changing account from ''{1}'' to ''{2}'' ...'
        'InfoServiceUpdated'                 = '  {0}: Service account updated successfully.'
        'InfoHADRActivating'                 = '  {0}: Activating HADR ...'
        'InfoSQLReady'                       = '  {0}: Waiting for SQL Server readiness ...'
        'InfoHADRActive'                     = '  {0}: HADR activated – SQL Server ready.'
        'InfoHADRAlreadyActive'              = '  {0}: HADR already active – skipped.'
        'InfoEndpointCreating'               = '  {0}: Creating endpoint ...'
        'InfoEndpointExists'                 = '  {0}: Endpoint already exists – skipped.'
        'InfoLoginCreating'                  = '  {0}: Creating login ''{1}'' ...'
        'InfoLoginExists'                    = '  {0}: Login ''{1}'' already exists – skipped.'
        'InfoDomainUserLogin'                = '  {0}: Login created (DOMAIN\User).'
        'InfoUPNFormat'                      = '  {0}: Trying UPN format ''{1}'' ...'
        'InfoUPNLoginSuccess'                = '  {0}: Login created (UPN format).'
        'InfoCertAuthSetup'                  = '  {0}: Switching endpoint to certificate authentication ...'
        'InfoConnectGranted'                 = '  {0}: CONNECT permission set for ''{1}''.'
        'InfoDatabaseCreating'               = '  Creating database ...'
        'InfoDatabaseExists'                 = '  Database ''{0}'' already exists.'
        'InfoRecoveryFull'                   = '  Setting recovery model to FULL ...'
        'InfoRecoveryFullSet'                = '  Recovery model: FULL'
        'InfoBackupCreating'                 = '  Creating initial full backup ...'
        'InfoBackupSuccess'                  = '  Backup successful: {0}'
        'InfoAGCreating'                     = '  Creating AG via T-SQL ...'
        'InfoSecondaryJoining'               = '  {0}: Joining AG ...'
        'InfoFailoverModeSet'                = '  {0}: Setting failover mode to ''{1}'' ...'
        'InfoListenerCreating'               = '  Creating listener ...'
        'InfoListenerNotVisible'             = '  AG not yet visible – waiting 10s (attempt {0}/6) ...'
        'InfoJobName'                        = '  Job name: ''{0}''{1}'
        'InfoJobUpdate'                      = '  {0}: Job ''{1}'' already exists – updating.'
        'InfoJobSuccess'                     = '  {0}: Job ''{1}'' created (daily at 02:00).'
        'InfoSPNCheck'                       = '  Checking SPNs for account: {0}'
        'InfoSPNFound'                       = '  Found MSSQLSvc SPNs: {0}'
        'InfoSPNOK'                          = '  OK  {0}'
        'InfoAllSPNsValid'                   = '  All expected SPNs registered – no SSPI issues expected.'
        'InfoTempLoginRemoving'              = '  Removing temporary login ''{0}'' ...'
        'InfoLogfileSaved'                   = 'Log saved: {0}'
        'InfoClusterSettingsSaved'           = 'Cluster settings backed up: {0}'
        'InfoADRequestSaved'                 = '  AD team request file saved: {0}'
        'InfoModuleVersion'                  = '{0} v{1}  – OK'
        'InfoProcessing'                     = 'This node ({0}) is not primary ({1}) - no sync needed.'
        'InfoSyncTo'                         = 'Syncing from {0} to {1} ...'
        'InfoMixedModeActive'                = '  {0}: Mixed-Mode already active (LoginMode=2) – OK.'
        'InfoMixedModeActivating'            = '  {0}: Restarting service (Mixed-Mode activation) ...'
        'InfoMixedModeActivated'             = '  {0}: Mixed-Mode activated, SQL Server ready.'
        'InfoCertCreating'                   = '  {0}: Creating certificate ''{1}'' ...'
        'InfoCertCreated'                    = '  {0}: Certificate created and exported to ''{1}''.'
        'InfoCertAuthConfigured'             = '  {0}: Endpoint switched to certificate auth.'
        'InfoCertImported'                   = '  {0}: Certificate from ''{1}'' imported, CONNECT set.'
        'InfoCertAuthComplete'               = '  Certificate-based endpoint authentication configured on all nodes.'
        'InfoConfigStarting'                 = 'Configuration starting  –  Primary: {0}'
        'InfoLoginOnAllNodes'                = '  Please execute the following T-SQL as sysadmin on ALL nodes:'
        'InfoLoginManually'                  = '  (e.g. via SSMS locally on the respective node or via RDP)'
        'InfoLoginContinueAfter'             = '  After execution on all nodes: Click ''Continue'' to proceed.'
        'InfoLoginCredentials'               = '  Login: {0}   Password: {1}'
        'InfoUnableToCreate'                 = '  Neither Install-WindowsFeature nor Add-WindowsCapability available.'
        'InfoAGStatusOK'                     = 'AG ''{0}''  |  Sync: {1}  |  Primary: {2}'
        'InfoReplicaStatus'                  = '  Replica: {0}  |  Role: {1}  |  Sync: {2}'
        'InfoFinished'                       = 'Complete.'
        'InfoSQLAuthSuccess'                 = '  SQL auth ''{0}'': OK'
        'InfoSQLAuthOnAllSuccess'            = '  SQL auth on all nodes successful – configuration continuing.'
        'InfoNodesToChange'                  = '  The following nodes are not accessible via Windows auth (Kerberos):'
        'InfoEmptyLine'                      = ''
        'InfoUPNConverted'                   = '  UPN ''{0}'' converted: ''{1}'' (NetBIOS: {2})'
        'InfoNoAccountChange'                = '  Service account ''{0}'' matches the existing account – no update needed.'
        'InfoDomainUserNotResolvable'        = '  {0}: DOMAIN\User not resolvable (''{1}'')'
        'InfoUPNNotResolvable'               = '  {0}: UPN format also not resolvable – cross-domain AD lookup failed.'
        'InfoRegistryCleanupSuccess'         = '  Registry HadrAgNameToldMap cleaned on ''{0}''.'
        'InfoAgStatus'                       = 'AG ''{0}'' created on primary.'
        'InfoSecondarySynced'                = '  {0}: Joined, autoseed approved.'
        'InfoListenerExists'                 = '  Listener already exists – skipped.'

        # Warning Messages
        'WarnClusterNotReachable'            = 'Cluster not reachable: {0}'
        'WarnNodesReadFailed'                = 'Could not read nodes: {0}'
        'WarnListenerIncomplete'             = 'Listener information incomplete: {0}'
        'WarnListenerPortFallback'           = '  Listener port not in cluster – fallback: {0}'
        'WarnNoSQLService'                   = '{0}: No SQL Engine service found'
        'WarnSQLInfoReadFailed'              = '{0}: Could not read SQL info – {0}'
        'WarnClusterSettingsFailed'          = 'Could not back up cluster settings: {0}'
        'WarnListenerListFailed'             = 'Listener information incomplete: {0}'
        'WarnNetBIOSUnresolvable'            = '  NetBIOS name not resolvable – fallback: ''{0}'' (from UPN suffix, may be incorrect)'
        'WarnMixedModeNotActive'             = '  {0}: Mixed-Mode not active (LoginMode={1}) – activating ...'
        'WarnMixedModeCheckFailed'           = '  {0}: Mixed-Mode check failed – {0}'
        'WarnMixedModeManual'                = '  {0}: Please manually activate Mixed-Mode: Server Properties → Security → SQL Server and Windows Authentication mode'
        'WarnNoServiceAccount'               = '  No service account specified – step skipped.'
        'WarnPasswordMissing'                = '  New account ''{0}'' specified, but no password – step skipped.'
        'WarnOrphanedGroup'                  = '  Orphaned WSFC group ''{0}'' found – cleaning up ...'
        'WarnGroupCleanupFailed'             = '  Could not delete WSFC group: {0}'
        'WarnRegistryCleanupFailed'          = '  Registry not cleaned on ''{0}'': {0}'
        'WarnAGExists'                       = '  AG ''{0}'' already exists – step skipped.'
        'WarnModifyReplicaFailed'            = '  {0}: MODIFY REPLICA failed (not critical) – {0}'
        'WarnModifyReplicaError'             = '  {0}: MODIFY REPLICA error (not critical) – {0}'
        'WarnListenerIPMissing'              = '  Listener IP or port missing – skipped.'
        'WarnAGNotVisible'                   = '  AG not visible after 60s – listener step skipped.'
        'WarnStatusQueryFailed'              = 'Status query failed – {0}'
        'WarnSecondsNotSpelling'             = '  {0}: Joining AG ...'
        'WarnNoServiceAccountKnown'          = '  No service account known – SPN check skipped.'
        'WarnSPNMissing'                     = '  MISSING  {0}'
        'WarnSPNCount'                       = '  {0} SPN(s) missing. Without correct SPNs,'
        'WarnSPNAuth'                        = '  Windows authentication fails with SSPI context error.'
        'WarnAdTeamExecution'                = '  The following commands must be executed by a domain admin:'
        'WarnAGSeeding'                      = 'AG status not yet queryable – seeding may still be in progress.'
        'WarnConfirmPassword'                = "Service account changed to ''{0}''`nbut no password entered. Continue anyway?"
        'WarnLoginRemovedFailed'             = '    ''{0}'': Could not remove login – please check manually: {0}'
        'WarnModuleRestartNeeded'            = 'One or more modules were newly installed.`nThe current PowerShell session must be restarted`nfor all modules to load correctly.`n`nPlease run the script again after restart.'
        'WarnAccountValidationFailed'        = 'Service account changed to ''{0}'' – AD validation recommended.'
        'WarnNodesToImprovement'             = '  The following nodes are not accessible via Windows auth (Kerberos):'
        'WarnWindowsAuthFailed'              = '  Windows auth ''{0}'': failed – {0}'
        'WarnSecondarySecondJoin'            = '  {0}: Join failed – {0}'
        'WarnSQLAuthFailedNode'              = '  SQL auth ''{0}'': failed – {0}'
        'WarnLoginRetry'                     = '  Please check login and click ''Continue'' again.'
        'WarnSetupComplete'                  = 'After execution on all nodes: Click ''Continue'' to proceed.'
        'WarnLognotWritable'                 = 'Could not write log file: {0}'

        # Error Messages
        'ErrorClusterUnreachable'            = 'Cluster not reachable: {0}'
        'ErrorAccountNotInAD'                = 'Account not found in AD.'
        'ErrorADCheckFailed'                 = 'AD check failed: {0}'
        'ErrorWMIChange'                     = '  {0}: WMI Change() ReturnValue={1}'
        'ErrorAccountUpdateFailed'           = '  {0}: Error updating account – {0}'
        'ErrorHADRFailed'                    = '  {0}: HADR activation failed – {0}'
        'ErrorSQLNotReady'                   = '  {0}: SQL Server not reachable after 2 minutes.'
        'ErrorEndpointFailed'                = '  {0}: Endpoint error – {0}'
        'ErrorStep4Failed'                   = '  {0}: Error in step 4 – {0}'
        'ErrorDatabaseFailed'                = '  Database preparation failed – {0}'
        'ErrorAGCreationFailed'              = '  AG creation failed – {0}'
        'ErrorListenerFailed'                = '  Listener configuration failed – {0}'
        'ErrorJobFailed'                     = '  AG sync job failed – {0}'
        'ErrorJobCreationFailed'             = '  {0}: Job creation failed – {0}'
        'ErrorSPNCheckFailed'                = '  SPN check failed: {0}'
        'ErrorADTeamFileFailed'              = '  Could not write AD team file: {0}'
        'ErrorCertAuthFailed'                = '  {0}: Certificate setup failed – {0}'
        'ErrorManualRequired'                = '  MANUAL REQUIRED: CREATE LOGIN + GRANT CONNECT ON ENDPOINT by AD team'
        'ErrorConfigStep1'                   = '  {0}: Error updating account – {0}'
        'ErrorStep4General'                  = '  {0}: Error in step 4 – {0}'
        'ErrorListenerCreationFailed'        = '  Listener creation failed: {0}'

        # Dialog/MessageBox Titles
        'MsgTitleAccountCheck'               = 'Check Account'
        'MsgTitleError'                      = 'Error'
        'MsgTitleConfirm'                    = 'Confirmation'
        'MsgTitleADCheck'                    = 'AD Check'
        'MsgTitlePasswordMissing'            = 'Password Missing'
        'MsgTitleModuleInstallFailed'        = 'Module Installation Failed'
        'MsgTitleRestartRequired'            = 'Restart Required'

        # Dialog/MessageBox Content
        'MsgNoAccount'                       = 'Please first enter a service account in the PropertyGrid.'
        'MsgAccountFound'                    = "Account found:`nDisplay name: {0}`nUPN: {1}"
        'MsgAccountNotFound'                 = "Account not found:`n{0}"
        'MsgAGNameRequired'                  = 'Please enter an AG name.'
        'MsgListenerNameRequired'            = 'Please enter a listener name. No cluster role found - enter manually!'
        'MsgListenerIPRequired'              = 'Please enter a valid listener IP (IPv4). No cluster role found - enter manually!'
        'MsgListenerPortInvalid'             = 'Listener port must be between 1 and 65535.'
        'MsgListenerIsClusterName'           = 'Listener name must not be the cluster name. Please enter a separate listener name and a free IP.'
        'MsgListenerSubnetInvalid'           = 'Please enter a valid subnet mask (e.g. 255.255.255.0).'
        'MsgPreflightFailed'                 = "The pre-flight check found problems. Setup was NOT started and nothing was changed.`r`n`r`n{0}"
        'MsgTitlePreflight'                  = 'AlwaysOnSetup – pre-flight check'
        'BtnReset'                           = 'Reset'
        'BtnResetTooltip'                    = 'Reset AG name and listener settings to detected values'
        'InfoResetDone'                      = 'AG name and listener settings reset to detected values.'
        'InfoIPCheckOK'                      = 'IP address {0} resolved: {1}'
        'WarnIPCheckFail'                    = 'IP address {0} could not be resolved - please check!'
        'MsgConfigStarting'                  = "AlwaysOn configuration starting:`n`n" +
                                              "  AG name     : {0}`n" +
                                              "  Primary     : {1}`n" +
                                              "  Endpoint    : Port {2}`n" +
                                              "  Failover    : {3}`n" +
                                              "  Database    : {4}`n" +
                                              "{5}`n`n" +
                                              'Run now?'
        'MsgAccountChangeInfo'               = '  Account    : CHANGE  ''{0}''  →  ''{1}'''
        'MsgAccountNoChange'                 = '  Account    : unchanged ({0})'
    }
}

# ---------------------------------------------------------------------------
# Helper function for string translation
# ---------------------------------------------------------------------------
function T {
    param([string]$Key, [object[]]$f)
    $s = $script:LangStrings[$script:CurrentLang][$Key]
    if (-not $s) { return "[$Key]" }
    if ($f)      { return $s -f $f }
    return $s
}

# ---------------------------------------------------------------------------
# Update all UI control labels based on current language
# ---------------------------------------------------------------------------
function Update-UILanguage {
    $form.Text              = T 'FormTitle'
    $tabKonfig.Text         = T 'TabConfig'
    $tsBtnLoad.Text         = T 'BtnReload'
    $tsBtnLoad.ToolTipText  = T 'BtnReloadTooltip'
    $tsBtnValidate.Text     = T 'BtnValidate'
    $tsBtnValidate.ToolTipText = T 'BtnValidateTooltip'
    $tsBtnReset.Text        = T 'BtnReset'
    $tsBtnReset.ToolTipText = T 'BtnResetTooltip'
    if ($tsBtnLang) {
        $tsBtnLang.Text     = if ($script:CurrentLang -eq 'DE') { '🌐 EN' } else { '🌐 DE' }
    }
    $lblGrid.Text           = T 'LblConfig'
    $lblLog.Text            = T 'LblLog'
    $btnOK.Text             = T 'BtnOK'
    $btnClose.Text          = T 'BtnClose'
    $btnContinue.Text       = T 'BtnContinue'
    $btnCopySql.Text        = T 'BtnCopySql'
    $btnClearLog.Text       = T 'BtnClearLog'
    $btnSaveLog.Text        = T 'BtnSaveLog'
}

# ---------------------------------------------------------------------------
# Modul-Voraussetzungen prüfen und ggf. automatisch installieren
# ---------------------------------------------------------------------------
function Install-RequiredModule {
    param(
        [string]$ModuleName,
        [string]$InstallCommand = "Install-Module -Name '$ModuleName' -Scope AllUsers -Force -AllowClobber"
    )

    # Bereits in dieser Session geladen → sofort zurück, kein Import
    if (Get-Module -Name $ModuleName -ErrorAction SilentlyContinue) {
        $ver = (Get-Module -Name $ModuleName).Version
        Write-Host (T 'InfoAlreadyLoaded' -f $ModuleName, $ver)
        return $true
    }

    # Verfügbar aber noch nicht importiert?
    $available = Get-Module -ListAvailable -Name $ModuleName -ErrorAction SilentlyContinue |
                 Select-Object -First 1
    if ($available) {
        try {
            Import-Module -Name $ModuleName -Force -ErrorAction Stop
            Write-Host (T 'InfoImportSuccess' -f $ModuleName, $available.Version)
            return $true
        } catch {
            Write-Host (T 'InfoImportFailed' -f $ModuleName, $_)
        }
    }

    # Nicht vorhanden – Installation versuchen
    Write-Host (T 'InfoNotFound' -f $ModuleName)
    try {
        if (-not (Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue)) {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
        }
        Invoke-Expression $InstallCommand | Out-Null
        Import-Module -Name $ModuleName -Force -ErrorAction Stop
        $ver = (Get-Module -Name $ModuleName).Version
        Write-Host (T 'InfoInstallSuccess' -f $ModuleName, $ver)
        return $true
    } catch {
        Write-Host (T 'InfoInstallFailed' -f $ModuleName, $_)
        return $false
    }
}

# FailoverClusters: Windows-Feature (RSAT) – andere Installationsmethode
function Install-FailoverClustersModule {
    if (Get-Module -Name FailoverClusters -ErrorAction SilentlyContinue) { return $true }
    $available = Get-Module -ListAvailable -Name FailoverClusters -ErrorAction SilentlyContinue |
                 Select-Object -First 1
    if ($available) {
        try {
            Import-Module -Name FailoverClusters -Force -ErrorAction Stop
            Write-Host (T 'InfoFailoverClusterFound')
            return $true
        } catch { }
    }

    Write-Host (T 'InfoNotFound' -f 'FailoverClusters')
    try {
        # Windows Server: Install-WindowsFeature
        if (Get-Command Install-WindowsFeature -ErrorAction SilentlyContinue) {
            Install-WindowsFeature -Name RSAT-Clustering-PowerShell -IncludeManagementTools -ErrorAction Stop | Out-Null
        }
        # Windows 10/11 Client: DISM / Add-WindowsCapability
        elseif (Get-Command Add-WindowsCapability -ErrorAction SilentlyContinue) {
            Add-WindowsCapability -Online -Name 'Rsat.FailoverCluster.Management.Tools~~~~0.0.1.0' -ErrorAction Stop | Out-Null
        }
        else {
            throw (T 'InfoUnableToCreate')
        }

        Import-Module -Name FailoverClusters -Force -ErrorAction Stop
        Write-Host (T 'InfoFailoverClusterRSAT')
        return $true
    } catch {
        Write-Host "FailoverClusters FEHLER bei Installation: $_"
        return $false
    }
}

# --- Prüfungen durchführen (vor GUI-Start, Ausgabe in Konsole) ---
$script:moduleErrors = [System.Collections.Generic.List[string]]::new()

Write-Host "=== Modul-Voraussetzungen prüfen ==="

$fcOk = Install-FailoverClustersModule
if (-not $fcOk) {
    $script:moduleErrors.Add(
        "FailoverClusters-Modul konnte nicht installiert werden.`n" +
        "Bitte manuell installieren:`n" +
        "  Install-WindowsFeature -Name RSAT-Clustering-PowerShell -IncludeManagementTools`n" +
        "Danach PowerShell-Session neu starten."
    )
}

$dbaOk = Install-RequiredModule -ModuleName 'dbatools'
if (-not $dbaOk) {
    $script:moduleErrors.Add(
        "dbaTools-Modul konnte nicht geladen werden.`n" +
        "Bitte manuell installieren:`n" +
        "  Install-Module -Name dbatools -Scope AllUsers -Force -AllowClobber`n" +
        "Danach PowerShell-Session neu starten."
    )
}

# Neu-Start der Session erforderlich?
# Prüfen ob Module nach Installation zwar im Dateisystem, aber noch nicht im
# aktuellen Prozess verfügbar sind (kann bei manchen Windows-Feature-Installs vorkommen).
$script:restartRequired = $false
if ($fcOk  -and -not (Get-Module -Name FailoverClusters -ErrorAction SilentlyContinue)) {
    $script:restartRequired = $true
}
if ($dbaOk -and -not (Get-Module -Name dbatools        -ErrorAction SilentlyContinue)) {
    $script:restartRequired = $true
}

Write-Host "=== Modul-Prüfung abgeschlossen ==="

# ---------------------------------------------------------------------------
# INI-Konfiguration einlesen
# ---------------------------------------------------------------------------
$script:iniConfig = @{
    AG_SYNC_JOB_NAME = ''   # leer = Standardname verwenden
}
$iniFile = Join-Path $PSScriptRoot 'AlwaysOnSetup.ini'
if (Test-Path $iniFile) {
    Get-Content $iniFile | Where-Object { $_ -match '^\s*[^;].*=' } | ForEach-Object {
        $parts = $_ -split '=', 2
        $key   = $parts[0].Trim()
        $value = if ($parts.Count -gt 1) { $parts[1].Trim() } else { '' }
        if ($script:iniConfig.ContainsKey($key)) {
            $script:iniConfig[$key] = $value
        }
    }
    Write-Host (T 'InfoINILoaded' -f $iniFile)
}

# ---------------------------------------------------------------------------
# Hilfsfunktionen
# ---------------------------------------------------------------------------

function Write-RtfLog {
    param(
        [System.Windows.Forms.RichTextBox]$Rtb,
        [string]$Message,
        [System.Drawing.Color]$Color = [System.Drawing.Color]::Black,
        [switch]$Bold
    )
    $Rtb.SelectionStart  = $Rtb.TextLength
    $Rtb.SelectionLength = 0
    $Rtb.SelectionColor  = $Color
    if ($Bold) {
        $Rtb.SelectionFont = New-Object System.Drawing.Font($Rtb.Font, [System.Drawing.FontStyle]::Bold)
    } else {
        $Rtb.SelectionFont = $Rtb.Font
    }
    $timestamp = Get-Date -Format 'HH:mm:ss'
    $Rtb.AppendText("[$timestamp] $Message`n")
    $Rtb.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Write-RtfInfo    { param($Rtb,$Msg) Write-RtfLog -Rtb $Rtb -Message $Msg -Color ([System.Drawing.Color]::FromArgb(210, 210, 210)) }
function Write-RtfSuccess { param($Rtb,$Msg) Write-RtfLog -Rtb $Rtb -Message $Msg -Color ([System.Drawing.Color]::FromArgb(100, 220, 100)) -Bold }
function Write-RtfWarn    { param($Rtb,$Msg) Write-RtfLog -Rtb $Rtb -Message $Msg -Color ([System.Drawing.Color]::FromArgb(255, 200, 60)) }
function Write-RtfError   { param($Rtb,$Msg) Write-RtfLog -Rtb $Rtb -Message $Msg -Color ([System.Drawing.Color]::FromArgb(255, 100, 100)) -Bold }
function Write-RtfSection { param($Rtb,$Msg) Write-RtfLog -Rtb $Rtb -Message "=== $Msg ===" -Color ([System.Drawing.Color]::FromArgb(80, 180, 255)) -Bold }

function Test-ADAccount {
    param([string]$AccountName)
    try {
        # Domain-Anteil trennen falls vorhanden (DOMAIN\User oder user@domain)
        $samName = $AccountName -replace '^.*\\', '' -replace '@.*$', ''
        $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext(
            [System.DirectoryServices.AccountManagement.ContextType]::Domain
        )
        $user = [System.DirectoryServices.AccountManagement.UserPrincipal]::FindByIdentity($ctx, $samName)
        if ($null -ne $user) { return @{ Found = $true; DisplayName = $user.DisplayName; UPN = $user.UserPrincipalName } }

        # Als Gruppen-/Dienstkonto (MSA/gMSA) prüfen
        $computer = [System.DirectoryServices.AccountManagement.ComputerPrincipal]::FindByIdentity($ctx, $samName)
        if ($null -ne $computer) { return @{ Found = $true; DisplayName = $computer.DisplayName; UPN = $samName } }

        # Error-Schluessel immer setzen: StrictMode wirft beim Zugriff auf fehlende Schluessel
        return @{ Found = $false; Error = $null }
    } catch {
        return @{ Found = $false; Error = $_.Exception.Message }
    }
}

function Get-DefaultAgName {
    # Name der vorhandenen AG, sonst der erste freie Name SQLAG01..SQLAG99
    param([string]$ExistingAgName, [string[]]$TakenNames)
    if ($ExistingAgName) { return $ExistingAgName }
    foreach ($i in 1..99) {
        $name = 'SQLAG{0:d2}' -f $i
        if (@($TakenNames) -notcontains $name) { return $name }
    }
    return ''
}

function Get-ClusterAndSqlInfo {
    param([System.Windows.Forms.RichTextBox]$Rtb)

    Write-RtfSection -Rtb $Rtb -Msg 'Cluster- und SQL-Informationen einlesen'

    $info = [ordered]@{}

    # ---- Windows Failover Cluster ----
    try {
        $cluster = Get-Cluster
        $info['ClusterName'] = $cluster.Name.Trim()
        Write-RtfInfo -Rtb $Rtb -Msg "Cluster gefunden: $($cluster.Name.Trim())"
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "Cluster nicht erreichbar: $_"
        throw
    }

    # ---- Cluster Nodes ----
    try {
        $nodes = Get-ClusterNode | Select-Object -ExpandProperty Name
        $info['Node1'] = if ($nodes.Count -ge 1) { $nodes[0] } else { '' }
        $info['Node2'] = if ($nodes.Count -ge 2) { $nodes[1] } else { '' }
        $info['Node3'] = if ($nodes.Count -ge 3) { $nodes[2] } else { '' }
        Write-RtfInfo -Rtb $Rtb -Msg "Nodes: $($nodes -join ', ')"
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "Nodes konnten nicht gelesen werden: $_"
        throw
    }

    # ---- Cluster Rollen / Listener ----
    $listenerName  = ''
    $listenerIP    = ''
    $listenerPort  = 1433   # Fallback falls Cluster keinen Port liefert
    $listenerMask  = '255.255.255.0'   # Fallback falls Cluster keine Maske liefert
    $agRoleName    = ''                # AG-Rolle, aus der der Listener gelesen wurde
    $agRoleNames   = @()
    $roles         = @()
    try {
        $roles = Get-ClusterGroup
        Write-RtfInfo -Rtb $Rtb -Msg "Cluster-Rollen: $(($roles | Select-Object -ExpandProperty Name) -join ', ')"

        # Nur Rollen mit echter AG-Ressource kommen als Listener-Quelle in Frage. Reine Client
        # Access Points (Netzwerkname + IP ohne AG) gehören nicht zu diesem Setup: ihr Name und
        # ihre IP sind belegt; sie als Listener/AG-Name zu übernehmen, würde die fremde Rolle
        # später als "verwaist" zum Löschen anbieten.
        $allResources = @(Get-ClusterResource -ErrorAction SilentlyContinue)
        $agRoleNames  = @($allResources |
            Where-Object { (Get-ClusterObjectName $_.ResourceType) -eq 'SQL Server Availability Group' } |
            ForEach-Object { Get-ClusterObjectName $_.OwnerGroup } | Sort-Object -Unique)

        # Listener-Rolle: erste AG-Rolle mit Netzwerkname-Ressource
        foreach ($role in $roles) {
            $roleName = $role.Name.Trim()  # Trim cluster role names to avoid sync issues

            # Kernrolle ('Cluster Group' = Cluster-Name/-IP) und 'Available Storage' sind nie
            # ein Listener. Sonst würde bei gelöschter AG-Rolle der Cluster-Name als Listener
            # und AG-Name übernommen (ADD LISTENER scheitert dann mit WSFC-Fehler 5057).
            $groupType = if ($role.PSObject.Properties['GroupType']) { "$($role.GroupType)" } else { '' }
            $isCore    = $role.PSObject.Properties['IsCoreGroup'] -and $role.IsCoreGroup
            if ($isCore -or $groupType -in @('Cluster', 'AvailableStorage') -or
                $roleName -in @('Cluster Group', 'Available Storage')) { continue }

            $netNameRes = Get-ClusterResource | Where-Object {
                $_.OwnerGroup -eq $roleName -and $_.ResourceType -like '*Network Name*'
            } | Select-Object -First 1

            if ($netNameRes) {
                $candidate = Get-ClusterParameter -InputObject $netNameRes -Name Name -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue
                if (-not $candidate) { $candidate = $roleName }

                # Nie einen Node oder den Cluster selbst als Listener übernehmen: ist keine AG-Rolle
                # im Cluster, bleiben Listener-Name/-IP leer (manuell eintragen) statt falsch gefüllt.
                $notListener = @(@($nodes) + $info['ClusterName'] | ForEach-Object { "$_".Split('.')[0].Trim().ToLowerInvariant() } | Where-Object { $_ })
                if ($notListener -contains "$candidate".Split('.')[0].Trim().ToLowerInvariant() -or
                    $notListener -contains $roleName.Split('.')[0].ToLowerInvariant()) {
                    Write-RtfInfo -Rtb $Rtb -Msg "  Rolle '$roleName' (Netzwerkname '$candidate') ist ein Node bzw. der Cluster, kein Listener – übersprungen."
                    continue
                }
                if ($agRoleNames -notcontains $roleName) {
                    $capIps = @($allResources |
                        Where-Object { (Get-ClusterObjectName $_.OwnerGroup) -eq $roleName -and (Get-ClusterObjectName $_.ResourceType) -eq 'IP Address' } |
                        ForEach-Object { (Get-ClusterParameter -InputObject $_ -Name Address -ErrorAction SilentlyContinue).Value } |
                        Where-Object { $_ })
                    Write-RtfWarn -Rtb $Rtb -Msg "  Rolle '$roleName' (Netzwerkname '$candidate', IP $($capIps -join ', ')) enthält keine Availability Group – Name und IP sind belegt, nicht als Listener übernommen."
                    continue
                }
                $listenerName = $candidate
                $agRoleName   = $roleName

                $ipRes = Get-ClusterResource | Where-Object {
                    $_.OwnerGroup -eq $roleName -and $_.ResourceType -like '*IP Address*'
                } | Select-Object -First 1

                if ($ipRes) {
                    $listenerIP = Get-ClusterParameter -InputObject $ipRes -Name Address -ErrorAction SilentlyContinue |
                        Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue
                    $mask = Get-ClusterParameter -InputObject $ipRes -Name SubnetMask -ErrorAction SilentlyContinue |
                        Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue
                    if ($mask) { $listenerMask = $mask }

                    $probePort = Get-ClusterParameter -InputObject $ipRes -Name ProbePort -ErrorAction SilentlyContinue |
                        Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue
                    $netPort   = Get-ClusterParameter -InputObject $netNameRes -Name Port -ErrorAction SilentlyContinue |
                        Select-Object -ExpandProperty Value -ErrorAction SilentlyContinue

                    if ($probePort -and [int]$probePort -gt 0) {
                        $listenerPort = [int]$probePort
                        Write-RtfInfo -Rtb $Rtb -Msg "  Listener-Port aus ProbePort gelesen: $listenerPort"
                    } elseif ($netPort -and [int]$netPort -gt 0) {
                        $listenerPort = [int]$netPort
                        Write-RtfInfo -Rtb $Rtb -Msg "  Listener-Port aus Netzwerkname-Ressource gelesen: $listenerPort"
                    } else {
                        Write-RtfWarn -Rtb $Rtb -Msg "  Listener-Port nicht im Cluster hinterlegt – Fallback: $listenerPort"
                    }
                }
                break
            }
        }
        if (-not $listenerName) {
            Write-RtfWarn -Rtb $Rtb -Msg "Keine AG-Rolle mit Listener gefunden. Listener-Name und Listener-IP (vom AD-Team) muessen manuell eingetragen werden!"
            # Maske nicht raten: aus dem einzigen Client-Netz des Clusters übernehmen
            $clientNets = @(Get-ClusterNetwork -ErrorAction SilentlyContinue | Where-Object { [int]$_.Role -band 2 })
            if ($clientNets.Count -eq 1) {
                $listenerMask = "$($clientNets[0].AddressMask)".Trim()
                Write-RtfInfo -Rtb $Rtb -Msg "  Subnetzmaske aus dem Cluster-Netz $($clientNets[0].Address)/$listenerMask übernommen."
            } elseif ($clientNets.Count -gt 1) {
                Write-RtfWarn -Rtb $Rtb -Msg "  Mehrere Client-Netze im Cluster ($(($clientNets | ForEach-Object { "$($_.Address)/$($_.AddressMask)" }) -join ', ')): Subnetzmaske passend zur Listener-IP eintragen."
            }
        }
        Write-RtfInfo -Rtb $Rtb -Msg "Listener-Name: $listenerName  |  IP: $listenerIP  |  Port: $listenerPort  |  Maske: $listenerMask"
    } catch {
        Write-RtfWarn -Rtb $Rtb -Msg "Listener-Informationen unvollständig: $_"
    }

    $info['ListenerName'] = $listenerName
    $info['ListenerIP']   = $listenerIP
    $info['ListenerPort'] = $listenerPort
    $info['ListenerSubnetMask'] = $listenerMask

    # AG-Name: vorhandene AG behält ihren Namen (Wiederholungslauf), sonst SQLAG01, SQLAG02, ...
    # Der Listener-Name ist vorgegeben und bewusst nicht der AG-Name.
    if (-not $agRoleName -and $agRoleNames.Count -eq 1) { $agRoleName = $agRoleNames[0] }   # AG noch ohne Listener
    $takenNames = @($roles | ForEach-Object { Get-ClusterObjectName $_ })
    $toldMap = Get-Item -Path 'HKLM:\Cluster\HadrAgNameToldMap' -ErrorAction SilentlyContinue
    if ($toldMap) { $takenNames += @($toldMap.GetValueNames()) }
    $info['AGName'] = Get-DefaultAgName -ExistingAgName $agRoleName -TakenNames $takenNames
    Write-RtfInfo -Rtb $Rtb -Msg "AG-Name: $($info['AGName'])"

    # ---- SQL Server Instanzen pro Node ----
    $sqlInstances   = @()
    $serviceAccount = ''
    $nodeAccounts   = [ordered]@{}   # Node -> Dienstkonto laut WMI (fuer Abweichungs-Check)
    $alwaysOnStates = @()
    $sqlMajor       = 0

    foreach ($node in ($nodes | Where-Object { $_ })) {
        try {
            # SQL-Dienst per WMI – kein dbaTools
            $svc = Get-WmiObject -ComputerName $node -Class Win32_Service `
                   -Filter "Name='MSSQLSERVER' OR Name LIKE 'MSSQL$%'" `
                   -ErrorAction SilentlyContinue |
                   Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' } |
                   Select-Object -First 1

            if ($svc) {
                $instName = if ($svc.Name -eq 'MSSQLSERVER') { $node }
                            else { "$node\$($svc.Name -replace '^MSSQL\$','')" }
                $sqlInstances += $instName
                if (-not $serviceAccount) { $serviceAccount = $svc.StartName }
                $nodeAccounts[$node] = $svc.StartName

                # HADR-Status per T-SQL direkt abfragen
                $aoEnabled = $false
                try {
                    $aoEnabled = (Invoke-DbaQuery -SqlInstance $instName -EnableException `
                        -Query "SELECT CAST(SERVERPROPERTY('IsHadrEnabled') AS int) AS v").v -eq 1
                } catch { }

                # SQL-Hauptversion (16 = 2022, 17 = 2025); kleinste Version aller Nodes zaehlt
                try {
                    $major = [int](Invoke-DbaQuery -SqlInstance $instName -EnableException `
                        -Query "SELECT CAST(SERVERPROPERTY('ProductMajorVersion') AS int) AS v").v
                    if ($major -gt 0 -and ($sqlMajor -eq 0 -or $major -lt $sqlMajor)) { $sqlMajor = $major }
                } catch { }

                $alwaysOnStates +="$($node): $(if($aoEnabled){'Aktiviert'}else{'Deaktiviert'})"
                Write-RtfInfo -Rtb $Rtb -Msg "$node  –  Dienst: $($svc.DisplayName)  |  Konto: $($svc.StartName)  |  AlwaysOn: $(if($aoEnabled){'AN'}else{'AUS'})"
            } else {
                Write-RtfWarn -Rtb $Rtb -Msg "$($node): Kein SQL-Engine-Dienst gefunden"
                $sqlInstances += $node
            }
        } catch {
            Write-RtfWarn -Rtb $Rtb -Msg "$($node): SQL-Info nicht lesbar – $_"
            $sqlInstances += $node
        }
    }

    # Check: laufen alle Nodes unter demselben Dienstkonto? Die Replikate authentifizieren sich
    # per Windows-Auth mit dem Dienstkonto des Partners; ein abweichendes Konto hat auf dem
    # anderen Node kein CONNECT auf HADR_Endpoint (Fehler 1418 / DISCONNECTED).
    $distinctAccounts = @($nodeAccounts.Values | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Select-Object -Unique)
    $accountMismatch  = ($distinctAccounts.Count -gt 1)
    if ($accountMismatch) {
        Write-RtfWarn -Rtb $Rtb -Msg 'WARNUNG: Die Nodes laufen unter unterschiedlichen SQL-Dienstkonten:'
        foreach ($k in $nodeAccounts.Keys) { Write-RtfWarn -Rtb $Rtb -Msg "    $k  ->  $($nodeAccounts[$k])" }
        Write-RtfWarn -Rtb $Rtb -Msg '  Das Tool uebernimmt nur das Konto des ersten Nodes. Auf allen Nodes dasselbe Domaenenkonto verwenden:'
        Write-RtfWarn -Rtb $Rtb -Msg '  Konto + Passwort eintragen, Schritt 1 setzt es dann auf allen Nodes (Dienst-Neustart).'
    }
    $info['NodeServiceAccounts']    = ($nodeAccounts.Keys | ForEach-Object { "$_=$($nodeAccounts[$_])" }) -join '|'
    $info['ServiceAccountMismatch'] = $accountMismatch

    # Backup-Pfad per T-SQL statt Get-DbaDefaultPath
    $bakupPath = 'C:\System\Backups'
    try {
        $pathResult = Invoke-DbaQuery -SqlInstance $sqlInstances[0] -ErrorAction SilentlyContinue `
            -Query "EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'BackupDirectory'" |
            Select-Object -First 1
        if ($pathResult -and $pathResult.Data) { $bakupPath = $pathResult.Data }
    } catch { }

    $info['SqlInstance1']   = if ($sqlInstances.Count -ge 1) { $sqlInstances[0] } else { $nodes[0] }
    $info['SqlInstance2']   = if ($sqlInstances.Count -ge 2) { $sqlInstances[1] } else { '' }
    $info['SqlInstance3']   = if ($sqlInstances.Count -ge 3) { $sqlInstances[2] } else { '' }
    $info['ServiceAccount']         = $serviceAccount
    $info['OriginalServiceAccount'] = $serviceAccount   # Unveränderter Referenzwert für Änderungsvergleich
    $info['ServicePassword']        = ''
    $info['AlwaysOnStatus'] = $alwaysOnStates -join ' | '
    $info['SqlMajorVersion'] = $sqlMajor
    $info['EndpointPort']   = 5022
    $info['FailoverMode']   = 'Automatic'   # Automatic | Manual
    $info['TestDatabase']   = 'AlwaysOnTest'
    $info['BackupShare']    = $bakupPath

    Write-RtfSuccess -Rtb $Rtb -Msg 'Einlesen abgeschlossen.'
    return $info
}

# ---------------------------------------------------------------------------
# PropertyGrid-Descriptor-Klasse  (TypeDescriptor / ExpandableObject)
# ---------------------------------------------------------------------------
Add-Type -Language CSharp @'
using System;
using System.ComponentModel;
using System.Collections.Generic;

[TypeConverter(typeof(ExpandableObjectConverter))]
public class NodeConfig {
    [Category("Node")]
    [DisplayName("SQL-Instanz")]
    [Description("SQL Server Instanzname dieses Nodes")]
    [ReadOnly(true)]
    public string SqlInstance { get; set; }

    [Category("Node")]
    [DisplayName("Hostname")]
    [Description("Windows-Hostname des Cluster-Nodes")]
    [ReadOnly(true)]
    public string Hostname { get; set; }

    [Category("Node")]
    [DisplayName("AlwaysOn-Status")]
    [Description("Aktueller AlwaysOn/HADR-Status")]
    [ReadOnly(true)]
    public string AlwaysOnStatus { get; set; }

    public override string ToString() { return SqlInstance ?? Hostname ?? ""; }
}

public class FailoverModeConverter : StringConverter {
    public override bool GetStandardValuesSupported(ITypeDescriptorContext ctx) { return true; }
    public override bool GetStandardValuesExclusive(ITypeDescriptorContext ctx) { return true; }
    public override StandardValuesCollection GetStandardValues(ITypeDescriptorContext ctx) {
        return new StandardValuesCollection(new[] { "Automatic", "Manual" });
    }
}

public class AuthModeConverter : StringConverter {
    public override bool GetStandardValuesSupported(ITypeDescriptorContext ctx) { return true; }
    public override bool GetStandardValuesExclusive(ITypeDescriptorContext ctx) { return true; }
    public override StandardValuesCollection GetStandardValues(ITypeDescriptorContext ctx) {
        return new StandardValuesCollection(new[] { "Auto", "SQL-Login" });
    }
}

public class BackupPreferenceConverter : StringConverter {
    public override bool GetStandardValuesSupported(ITypeDescriptorContext ctx) { return true; }
    public override bool GetStandardValuesExclusive(ITypeDescriptorContext ctx) { return true; }
    public override StandardValuesCollection GetStandardValues(ITypeDescriptorContext ctx) {
        return new StandardValuesCollection(new[] { "Primary", "Secondary" });
    }
}

public class AgConfig : ICustomTypeDescriptor {
    // Kleinste SQL-Hauptversion aller Nodes (0 = unbekannt). Ab 2025 (17) ist Backup auf Secondary waehlbar.
    [Browsable(false)]
    public int SqlMajorVersion { get; set; }

    // ---- ICustomTypeDescriptor: Backup-Praeferenz vor SQL 2025 schreibgeschuetzt ----
    public AttributeCollection GetAttributes() { return TypeDescriptor.GetAttributes(GetType()); }
    public string GetClassName() { return TypeDescriptor.GetClassName(GetType()); }
    public string GetComponentName() { return TypeDescriptor.GetComponentName(GetType()); }
    public TypeConverter GetConverter() { return TypeDescriptor.GetConverter(GetType()); }
    public EventDescriptor GetDefaultEvent() { return TypeDescriptor.GetDefaultEvent(GetType()); }
    public PropertyDescriptor GetDefaultProperty() { return TypeDescriptor.GetDefaultProperty(GetType()); }
    public object GetEditor(Type editorBaseType) { return TypeDescriptor.GetEditor(GetType(), editorBaseType); }
    public EventDescriptorCollection GetEvents(Attribute[] attributes) { return TypeDescriptor.GetEvents(GetType(), attributes); }
    public EventDescriptorCollection GetEvents() { return TypeDescriptor.GetEvents(GetType()); }
    public object GetPropertyOwner(PropertyDescriptor pd) { return this; }
    public PropertyDescriptorCollection GetProperties() { return GetProperties(null); }
    public PropertyDescriptorCollection GetProperties(Attribute[] attributes) {
        PropertyDescriptorCollection src = TypeDescriptor.GetProperties(GetType(), attributes);
        List<PropertyDescriptor> list = new List<PropertyDescriptor>();
        foreach (PropertyDescriptor pd in src) {
            if (pd.Name == "BackupPreference" && SqlMajorVersion < 17)
                list.Add(TypeDescriptor.CreateProperty(GetType(), pd, new ReadOnlyAttribute(true)));
            else
                list.Add(pd);
        }
        return new PropertyDescriptorCollection(list.ToArray());
    }

    // ---- Cluster ----
    [Category("1 - Cluster")]
    [DisplayName("Cluster-Name")]
    [ReadOnly(true)]
    public string ClusterName { get; set; }

    [Category("1 - Cluster")]
    [DisplayName("Listener-Name")]
    [Description("Listener-Name (automatisch erkannt oder manuell eintragen wenn keine Cluster-Rolle gefunden)")]
    public string ListenerName { get; set; }

    [Category("1 - Cluster")]
    [DisplayName("Listener-IP")]
    [Description("IPv4-Adresse des AG-Listeners (vom Cluster gelesen oder manuell eintragen, z.B. wenn die Cluster-Rolle vorher geloescht wurde)")]
    public string ListenerIP { get; set; }

    [Category("1 - Cluster")]
    [DisplayName("Listener-Port")]
    [Description("TCP-Port des AG-Listeners (vom Cluster gelesen oder manuell eintragen, Default: 1433)")]
    public int ListenerPort { get; set; }

    [Category("1 - Cluster")]
    [DisplayName("Listener-Subnetzmaske")]
    [Description("Subnetzmaske der Listener-IP (vom Cluster gelesen oder manuell eintragen, Default: 255.255.255.0)")]
    public string ListenerSubnetMask { get; set; }

    // ---- Nodes ----
    [Category("2 - Nodes")]
    [DisplayName("Node 1")]
    [TypeConverter(typeof(ExpandableObjectConverter))]
    public NodeConfig Node1 { get; set; }

    [Category("2 - Nodes")]
    [DisplayName("Node 2")]
    [TypeConverter(typeof(ExpandableObjectConverter))]
    public NodeConfig Node2 { get; set; }

    [Category("2 - Nodes")]
    [DisplayName("Node 3")]
    [TypeConverter(typeof(ExpandableObjectConverter))]
    public NodeConfig Node3 { get; set; }

    // ---- AG-Konfiguration ----
    [Category("3 - Availability Group")]
    [DisplayName("AG-Name")]
    [Description("Name der Availability Group (Default = Listener-Rolle)")]
    public string AGName { get; set; }

    [Category("3 - Availability Group")]
    [DisplayName("Endpoint-Port")]
    [Description("TCP-Port des Datenbank-Spiegelungs-Endpoints (Default: 5022)")]
    public int EndpointPort { get; set; }

    [Category("3 - Availability Group")]
    [DisplayName("Failover-Modus")]
    [Description("Automatic = automatisches Failover; Manual = manuell")]
    [TypeConverter(typeof(FailoverModeConverter))]
    public string FailoverMode { get; set; }

    [Category("3 - Availability Group")]
    [DisplayName("Backup-Präferenz")]
    [Description("Primary = Backups nur auf dem Primary (Default); Secondary = Backups auf dem Secondary. Auswahl erst ab SQL Server 2025 möglich (lizenzkonform), davor fest Primary.")]
    [TypeConverter(typeof(BackupPreferenceConverter))]
    public string BackupPreference { get; set; }

    [Category("3 - Availability Group")]
    [DisplayName("Test-Datenbank")]
    [Description("Name der automatisch erstellten und per Autoseed verteilten Testdatenbank")]
    public string TestDatabase { get; set; }

    [Category("3 - Availability Group")]
    [DisplayName("Backup-Share")]
    [Description("UNC-Pfad für initiales Backup (wird nur bei Non-Autoseed benötigt)")]
    public string BackupShare { get; set; }

    // ---- Dienstkonto ----
    [Category("4 - SQL Service-Konto")]
    [DisplayName("Dienst-Konto")]
    [Description("Domänenkonto für SQL Server-Dienst (DOMAIN\\User)")]
    public string ServiceAccount { get; set; }

    [Category("4 - SQL Service-Konto")]
    [DisplayName("Kennwort")]
    [Description("Passwort des SQL Service-Kontos")]
    [PasswordPropertyText(true)]
    public string ServicePassword { get; set; }

    // ---- Setup-Verbindung ----
    [Category("5 - Setup-Verbindung")]
    [DisplayName("Setup-Authentifizierung")]
    [Description("Auto = Windows-Auth nur wenn Kerberos zu allen entfernten Nodes funktioniert, sonst temporaeres SQL-Login (wird am Ende entfernt). SQL-Login = immer temporaeres SQL-Login.")]
    [TypeConverter(typeof(AuthModeConverter))]
    public string AuthMode { get; set; }

}
'@

# ---------------------------------------------------------------------------
# Skript-weiter Policy-Name (einmalig änderbar)
# ---------------------------------------------------------------------------
$script:pbmPolicyName = 'New Login_Enforce Passwort Policy'

# ---------------------------------------------------------------------------
# Hilfsfunktion: PBM-Policy auf allen Nodes aktivieren oder deaktivieren
# $Enable = $true → aktivieren, $false → deaktivieren
# Verwendet $sqlCred wenn übergeben, sonst Windows-Auth
# ---------------------------------------------------------------------------
$script:pbmDisabledNodes = @()   # Instanzen, auf denen das Tool die Policy deaktiviert hat

function Set-PbmPolicy {
    param(
        [bool]$Enable,
        [object[]]$Nodes,
        [System.Management.Automation.PSCredential]$SqlCred,
        [System.Windows.Forms.RichTextBox]$Rtb
    )
    $state  = if ($Enable) { 1 } else { 0 }
    $action = if ($Enable) { 'aktiviert' } else { 'deaktiviert' }
    $query  = "EXEC msdb.dbo.sp_syspolicy_update_policy @name = N'$($script:pbmPolicyName)', @is_enabled = $state"

    foreach ($nc in $Nodes) {
        $instance   = if ($nc -is [string]) { $nc } else { $nc.SqlInstance }
        $targetHost = ($instance -split '\\')[0]

        # Nur wieder aktivieren, was das Tool selbst deaktiviert hat
        if ($Enable -and $script:pbmDisabledNodes -notcontains $instance) { continue }

        # Nur deaktivieren, wenn die Policy existiert und aktiv ist
        if (-not $Enable) {
            try {
                $pol = Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCred -Database msdb -EnableException `
                    -Query "SELECT CAST(is_enabled AS int) AS e FROM msdb.dbo.syspolicy_policies WHERE name = N'$($script:pbmPolicyName)'"
                if (-not $pol -or $pol.e -ne 1) {
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($instance): Policy '$($script:pbmPolicyName)' nicht vorhanden oder inaktiv – nichts zu tun."
                    continue
                }
            } catch { }
        }

        $done = $false
        # Erst per SQL-Auth oder Windows-Auth (je nach $SqlCred)
        try {
            Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCred `
                -Database msdb -Query $query -EnableException
            Write-RtfInfo -Rtb $Rtb -Msg "  $($instance): Policy '$($script:pbmPolicyName)' $action."
            $done = $true
        } catch { }

        # Fallback: PSRemoting (lokal auf Ziel-Node, kein Kerberos-Hop nötig)
        if (-not $done) {
            try {
                Invoke-Command -ComputerName $targetHost -ErrorAction Stop -ScriptBlock {
                    param($inst, $q)
                    sqlcmd -S $inst -E -d msdb -Q $q 2>&1 | Out-Null
                } -ArgumentList $instance, $query
                Write-RtfInfo -Rtb $Rtb -Msg "  $($instance): Policy '$($script:pbmPolicyName)' $action (via PSRemoting)."
                $done = $true
            } catch {
                Write-RtfWarn -Rtb $Rtb -Msg "  $($instance): Policy '$($script:pbmPolicyName)' konnte nicht $action werden."
            }
        }

        if ($done) {
            if ($Enable) {
                $script:pbmDisabledNodes = @($script:pbmDisabledNodes | Where-Object { $_ -ne $instance })
            } elseif ($script:pbmDisabledNodes -notcontains $instance) {
                $script:pbmDisabledNodes += $instance
            }
        }
    }
}

# ---------------------------------------------------------------------------
function New-RandomPassword {
    # Nur Zeichen die weder in T-SQL-Strings (kein ') noch in PowerShell-Strings (kein ` $ @ ")
    # noch in XML/Batch-Kontexten problematisch sind.
    # SQL Server Password Policy: min. 1 Großbuchstabe, 1 Kleinbuchstabe, 1 Ziffer, 1 Sonderzeichen.
    $lower   = 'abcdefghijkmnpqrstuvwxyz'.ToCharArray()
    $upper   = 'ABCDEFGHJKLMNPQRSTUVWXYZ'.ToCharArray()
    $digits  = '23456789'.ToCharArray()
    $special = '!#%&*-=?'.ToCharArray()   # kein ' ` $ @ " \ / + die T-SQL oder PS stören
    $all     = $lower + $upper + $digits + $special

    $rng   = [System.Security.Cryptography.RNGCryptoServiceProvider]::new()
    $bytes = [byte[]]::new(28)
    $rng.GetBytes($bytes)
    $rng.Dispose()

    # Mindestens 1 aus jeder Gruppe garantieren (erste 4 Bytes)
    $pwd = [System.Collections.Generic.List[char]]::new()
    $pwd.Add($lower[$bytes[0]  % $lower.Length])
    $pwd.Add($upper[$bytes[1]  % $upper.Length])
    $pwd.Add($digits[$bytes[2] % $digits.Length])
    $pwd.Add($special[$bytes[3] % $special.Length])

    # Restliche Zeichen aus dem Gesamtvorrat
    for ($i = 4; $i -lt $bytes.Length; $i++) {
        $pwd.Add($all[$bytes[$i] % $all.Length])
    }

    # Fisher-Yates-Shuffle damit die garantierten Zeichen nicht immer vorne stehen
    for ($i = $pwd.Count - 1; $i -gt 0; $i--) {
        $j   = $bytes[$i % $bytes.Length] % ($i + 1)
        $tmp = $pwd[$i]; $pwd[$i] = $pwd[$j]; $pwd[$j] = $tmp
    }

    return -join $pwd
}

# ---------------------------------------------------------------------------
# Hilfsfunktion: Findet einen gültigen sysadmin-Login für Job/Endpoint Owner
# (Handhabe: 'sa' könnte umbenannt oder deaktiviert sein)
# ---------------------------------------------------------------------------
function Get-ValidSysAdminLogin {
    param (
        [string]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string]$PreferredLogin  # z.B. ServiceAccount wenn bekannt
    )

    # PreferredLogin nur, wenn es als Login existiert und sysadmin ist
    if ($PreferredLogin) {
        try {
            $result = Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCredential -EnableException `
                -Query "SELECT name FROM sys.server_principals WHERE name = N'$PreferredLogin' AND IS_SRVROLEMEMBER('sysadmin', name) = 1"
            if ($result) { return $PreferredLogin }
        } catch { }
    }

    # 'sa' über die SID 0x01 – liefert den aktuellen Namen auch wenn umbenannt.
    # Deaktiviert ist als Job-/Endpoint-Owner unkritisch.
    try {
        $result = Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCredential -EnableException `
            -Query "SELECT name FROM sys.server_principals WHERE sid = 0x01"
        if ($result) { return $result.name }
    } catch { }

    # Fallback: erster sysadmin-Login, keine Windows-Gruppe (Agent lehnt Gruppen als Owner ab)
    try {
        $result = Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCredential -EnableException `
            -Query "SELECT TOP 1 name FROM sys.server_principals WHERE type IN ('S','U') AND IS_SRVROLEMEMBER('sysadmin', name) = 1 AND name NOT LIKE '##%' AND name NOT LIKE 'AGSetup[_]%' ORDER BY name"
        if ($result) { return $result.name }
    } catch { }

    # Letzter Resort: 'sa' (könnte fehlschlagen, aber dann ist sowieso was falsch)
    return 'sa'
}

# ---------------------------------------------------------------------------
# Hilfsfunktion: Temporäres sysadmin-Login auf allen Nodes anlegen
# Gibt PSCredential zurück wenn SQL-Auth nötig war, sonst $null (Windows-Auth)
# $script:setupLoginName wird gesetzt damit Remove-SetupCredential aufräumen kann
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Hilfsfunktion: Temporäres sysadmin-Login auf allen Nodes anlegen
# Gibt PSCredential zurück wenn SQL-Auth nötig war, sonst $null (Windows-Auth)
# $script:setupLoginName wird gesetzt damit Remove-SetupCredential aufräumen kann
# ---------------------------------------------------------------------------
$script:setupLoginName  = $null
$script:setupLoginNodes = @()
$script:setupLoginCred  = $null   # Wird von Start-AlwaysOnConfiguration nach Weiter-Klick befüllt
$script:setupLoginSql   = ''      # T-SQL-Block für das manuelle Anlegen (Zwischenablage)
$script:logSecrets      = [System.Collections.Generic.List[string]]::new()   # Werte, die nie in eine Logdatei dürfen

# Passwörter vor dem Schreiben einer Logdatei maskieren. Das Live-Fenster zeigt sie im
# manuellen Weg weiter an (Login-T-SQL), die gespeicherten Dateien enthalten nur ********.
function Hide-LogSecret {
    param([string]$Text)
    foreach ($s in $script:logSecrets) {
        if ($s) { $Text = $Text.Replace($s, '********') }
    }
    return $Text
}

function Copy-SetupSqlToClipboard {
    param([System.Windows.Forms.RichTextBox]$Rtb)
    if (-not $script:setupLoginSql) { return }
    try {
        # Clipboard braucht STA – powershell.exe 5.1 läuft standardmäßig als STA
        [System.Windows.Forms.Clipboard]::SetText($script:setupLoginSql)
        Write-RtfSuccess -Rtb $Rtb -Msg (T 'InfoSqlCopied' -f $script:setupLoginName)
    } catch {
        Write-RtfWarn -Rtb $Rtb -Msg (T 'WarnSqlCopyFailed' -f $_.Exception.Message)
    }
}

$script:mixedModeChanged = @()   # Nodes, auf denen das Tool Mixed-Mode eingeschaltet hat

function Get-SqlInstanceParts {
    # 'HOST', 'HOST\INST', 'HOST\INST,1433'  ->  Instanzname + Dienstname
    param([string]$SqlInstance)
    $inst = if ($SqlInstance -match '\\') { (($SqlInstance -split '\\')[1] -split ',')[0] } else { 'MSSQLSERVER' }
    $svc  = if ($inst -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { 'MSSQL$' + $inst }
    return @{ Instance = $inst; Service = $svc }
}

function Wait-SqlInstanceReady {
    # Bereit = Instanz antwortet. Eine abgelehnte Anmeldung zählt auch: nach dem
    # Zurückstellen auf Windows-Auth ist keine SQL-Anmeldung mehr möglich.
    param([string]$SqlInstance, $SqlCred, [int]$TimeoutSec = 120)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCred -EnableException -Query 'SELECT 1 AS ok' | Out-Null
            return $true
        } catch {
            if ("$($_.Exception.Message) $($_.Exception.InnerException)" -match 'Login failed|Anmeldung|18456') { return $true }
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Set-SqlInstanceRegDword {
    # DWORD-Wert per T-SQL in der Instanz-Registry setzen (xp_instance_regwrite löst den
    # Instanzschlüssel selbst auf, kein WinRM nötig). Braucht sysadmin. Liest danach zurück,
    # weil die xp_instance_reg*-Prozeduren Fehler nicht immer als Ausnahme melden.
    # Gibt den alten Wert zurück (0, wenn er fehlte).
    param([string]$SqlInstance, [string]$SubKey, [string]$Name, [int]$Value, $SqlCred)
    $q = @"
DECLARE @old int, @new int;
EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'$SubKey', N'$Name', @old OUTPUT;
IF ISNULL(@old, -1) <> $Value
    EXEC master.dbo.xp_instance_regwrite N'HKEY_LOCAL_MACHINE', N'$SubKey', N'$Name', REG_DWORD, $Value;
EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'$SubKey', N'$Name', @new OUTPUT;
SELECT @old AS old, @new AS new;
"@
    $r = Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCred -EnableException -Query $q
    if ($r.new -isnot [int] -or $r.new -ne $Value) {
        throw "$Name nach xp_instance_regwrite ist '$($r.new)' statt $Value (Rechte?)"
    }
    if ($r.old -is [int]) { return $r.old } else { return 0 }
}

function Set-SqlLoginModeTsql {
    param([string]$SqlInstance, [int]$LoginMode, $SqlCred)
    Set-SqlInstanceRegDword -SqlInstance $SqlInstance -SubKey 'Software\Microsoft\MSSQLServer\MSSQLServer' `
        -Name 'LoginMode' -Value $LoginMode -SqlCred $SqlCred
}

function Set-SqlLoginModeRemoting {
    # Fallback über PSRemoting, wenn keine Windows-Anmeldung an der Instanz möglich ist.
    # Instanz-ID über 'Instance Names\SQL', also auch benannte Instanzen.
    param($Node, [int]$LoginMode)
    $parts = Get-SqlInstanceParts $Node.SqlInstance
    Invoke-Command -ComputerName $Node.Hostname -ErrorAction Stop -ArgumentList $parts.Instance, $LoginMode -ScriptBlock {
        param($inst, $newMode)
        $id = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -ErrorAction Stop).$inst
        if (-not $id) { throw "Instanz '$inst' nicht in der Registry gefunden" }
        $path = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$id\MSSQLServer"
        $cur  = (Get-ItemProperty -Path $path -ErrorAction Stop).LoginMode
        if ($cur -ne $newMode) { Set-ItemProperty -Path $path -Name LoginMode -Value $newMode -Type DWord -ErrorAction Stop }
        $cur
    }
}

function Restart-SqlServiceScm {
    # Dienst-Neustart über den Dienststeuerungs-Manager des Ziel-Hosts (RPC/SMB wie sc.exe,
    # kein WinRM). Abhängige Dienste (SQL Agent) werden mit gestoppt und wieder gestartet.
    param([string]$ComputerName, [string]$ServiceName, [System.Windows.Forms.RichTextBox]$Rtb, [int]$TimeoutSec = 120)
    Add-Type -AssemblyName System.ServiceProcess
    $timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    try {
        # GetServices meldet Zugriffs-/RPC-Fehler sofort; Eigenschaften eines nicht vorhandenen
        # Dienstes liefern unter PowerShell nur $null statt einer verständlichen Meldung.
        $svc = [System.ServiceProcess.ServiceController]::GetServices($ComputerName) |
            Where-Object { $_.ServiceName -eq $ServiceName }
        if (-not $svc) { throw "Dienst '$ServiceName' auf '$ComputerName' nicht gefunden" }
        $deps = @($svc.DependentServices | Where-Object { $_ -and $_.Status -eq 'Running' })
        foreach ($d in $deps) { $d.Stop(); $d.WaitForStatus('Stopped', $timeout) }
        $svc.Stop();  $svc.WaitForStatus('Stopped', $timeout)
        $svc.Start(); $svc.WaitForStatus('Running', $timeout)
    } catch {
        # Der eigentliche Grund (Zugriff verweigert, RPC-Server nicht verfügbar ...) steckt innen
        # Von innen nach außen, äußere Meldungen, die eine innere nur wiederholen, weglassen
        $chain = @(); $e = $_.Exception
        while ($e) { $chain = @($e.Message.Trim()) + $chain; $e = $e.InnerException }
        $msgs = @()
        foreach ($m in $chain) { if (-not @($msgs | Where-Object { $m.Contains($_) })) { $msgs += $m } }
        [array]::Reverse($msgs)
        throw ($msgs -join ' → ')
    }
    foreach ($d in $deps) {
        try { $d.Start() }
        catch { Write-RtfWarn -Rtb $Rtb -Msg "  $($ComputerName): Dienst '$($d.ServiceName)' nach Neustart nicht gestartet – $_" }
    }
}

function Restart-SqlService {
    # Erst über den Dienststeuerungs-Manager, PSRemoting nur als Fallback.
    # Wirft mit beiden Fehlermeldungen, wenn keiner der Wege klappt.
    param([string]$ComputerName, [string]$ServiceName, [System.Windows.Forms.RichTextBox]$Rtb)
    try {
        Restart-SqlServiceScm -ComputerName $ComputerName -ServiceName $ServiceName -Rtb $Rtb
    } catch {
        $scmErr = $_
        try {
            Invoke-Command -ComputerName $ComputerName -ErrorAction Stop -ArgumentList $ServiceName -ScriptBlock {
                param($svcName)
                $deps = @(Get-Service -Name $svcName -DependentServices | Where-Object { $_.Status -eq 'Running' })
                Restart-Service -Name $svcName -Force -ErrorAction Stop
                foreach ($d in $deps) { Start-Service -Name $d.Name -ErrorAction SilentlyContinue }
            }
        } catch {
            throw "Dienst-Neustart fehlgeschlagen (Dienststeuerung: $scmErr | PSRemoting: $_)"
        }
    }
}

function Enable-SqlHadr {
    # HADR ist keine sp_configure-Option: der Schalter HADR_Enabled liegt in der
    # Instanz-Registry (so setzt ihn auch der SQL Server Configuration Manager) und
    # wirkt erst nach einem Dienst-Neustart. Danach per SERVERPROPERTY prüfen.
    param($Node, $SqlCred, [System.Windows.Forms.RichTextBox]$Rtb)
    $parts    = Get-SqlInstanceParts $Node.SqlInstance
    $hostName = if ($Node.Hostname) { $Node.Hostname } else { ($Node.SqlInstance -split '\\')[0] }
    try {
        Set-SqlInstanceRegDword -SqlInstance $Node.SqlInstance -SubKey 'Software\Microsoft\MSSQLServer\MSSQLServer\HADR' `
            -Name 'HADR_Enabled' -Value 1 -SqlCred $SqlCred | Out-Null
        Write-RtfInfo -Rtb $Rtb -Msg "  $($Node.SqlInstance): HADR_Enabled = 1 gesetzt, Dienst-Neustart ($($parts.Service)) ..."
        Restart-SqlService -ComputerName $hostName -ServiceName $parts.Service -Rtb $Rtb
    } catch {
        # Zugriff verweigert (Fehler 5) o. ä.: der Weg über Registry/Dienststeuerung klappt nicht
        # in jeder Umgebung. Fallback wie manuell: dbatools (SQL-WMI-Provider + Dienst-Neustart).
        $nativeErr = $_
        Write-RtfWarn -Rtb $Rtb -Msg "  $($Node.SqlInstance): HADR-Aktivierung (Registry/Dienststeuerung) fehlgeschlagen – $nativeErr. Fallback: dbatools Enable-DbaAgHadr ..."
        try {
            Enable-DbaAgHadr -SqlInstance $Node.SqlInstance -Force -EnableException -Confirm:$false | Out-Null
        } catch {
            throw "HADR-Aktivierung fehlgeschlagen (Registry/Dienststeuerung: $nativeErr | dbatools: $_)"
        }
    }
    if (-not (Wait-SqlInstanceReady -SqlInstance $Node.SqlInstance -SqlCred $SqlCred)) {
        throw "SQL Server nach 2 Minuten noch nicht erreichbar"
    }
    $on = (Invoke-DbaQuery -SqlInstance $Node.SqlInstance -SqlCredential $SqlCred -EnableException `
        -Query "SELECT CAST(SERVERPROPERTY('IsHadrEnabled') AS int) AS v").v
    if ($on -ne 1) { throw "HADR nach dem Neustart nicht aktiv (IsHadrEnabled = $on) – ist der Node Mitglied des WSFC-Clusters?" }
}

$script:vcoToEnable = @()   # AD-Computerobjekte, die durch Löschen von Cluster-Ressourcen deaktiviert wurden

function Get-ListenerNetworkName {
    # DNS-Namen der Netzwerknamen-Ressourcen einer Cluster-Rolle (AG-Listener)
    param([string]$GroupName)
    Get-ClusterResource -ErrorAction SilentlyContinue |
        Where-Object { $_.OwnerGroup.Name -eq $GroupName -and $_.ResourceType.Name -eq 'Network Name' } |
        ForEach-Object { (Get-ClusterParameter -InputObject $_ -Name DnsName -ErrorAction SilentlyContinue).Value } |
        Where-Object { $_ }
}

function Remove-OrphanListenerResource {
    # Nur aufrufen, wenn SQL für die AG KEINEN Listener kennt: dann sind Netzwerkname- und
    # IP-Ressourcen in der AG-Rolle Reste eines fehlgeschlagenen ADD LISTENER.
    # Gibt 'none' (nichts da), 'kept' (Anwender hat das Löschen abgelehnt) oder
    # 'removed' zurück. Netzwerknamen werden nur nach ausdrücklichem Ja gelöscht.
    param([string]$GroupName, [System.Windows.Forms.RichTextBox]$Rtb)
    $res = @(Get-ClusterResource -ErrorAction SilentlyContinue |
        Where-Object { $_.OwnerGroup.Name -eq $GroupName -and @('Network Name', 'IP Address', 'IPv6 Address') -contains $_.ResourceType.Name } |
        Sort-Object { if ($_.ResourceType.Name -eq 'Network Name') { 0 } else { 1 } })   # Netzwerkname hängt von der IP ab
    if ($res.Count -eq 0) { return 'none' }
    $nn = @(Get-ListenerNetworkName -GroupName $GroupName)
    if ($nn.Count -gt 0 -and -not (Confirm-NetworkNameRemoval -Names $nn -What "die verwaisten Listener-Ressourcen ($(($res | ForEach-Object Name) -join ', '))")) {
        Write-RtfWarn -Rtb $Rtb -Msg "  Verwaiste Listener-Ressourcen NICHT gelöscht: $(($res | ForEach-Object Name) -join ', ')."
        return 'kept'
    }
    $removed = $false
    foreach ($r in $res) {
        try {
            Remove-ClusterResource -InputObject $r -Force -ErrorAction Stop
            Write-RtfWarn -Rtb $Rtb -Msg "  Verwaiste Cluster-Ressource '$($r.Name)' ($($r.ResourceType.Name)) entfernt."
            $removed = $true
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  Verwaiste Cluster-Ressource '$($r.Name)' nicht entfernt – $_. Bitte im Failovercluster-Manager löschen."
        }
    }
    if ($removed) { return 'removed' } else { return 'kept' }
}

function Confirm-NetworkNameRemoval {
    # Rückfrage vor jedem Löschen einer Netzwerknamen-Ressource: der Cluster deaktiviert
    # dabei das AD-Computerobjekt, und nur das AD-Team kann es wieder aktivieren.
    # Vorauswahl "Nein"; nur ein ausdrückliches "Ja" gibt $true zurück.
    param([string[]]$Names, [string]$What)
    $msg = "Das Tool möchte $What löschen.`r`n`r`n" +
           "ACHTUNG: Dabei deaktiviert Windows die AD-Computerobjekte:`r`n    $($Names -join ', ')`r`n`r`n" +
           "Ein Listener mit diesem Namen funktioniert danach erst wieder, wenn das AD-Team die Objekte aktiviert (Fehler 0x533).`r`n`r`n" +
           "Hat das AD-Team die Objekte vorbereitet, hier 'Nein' wählen: dann bleiben Rolle und AD-Objekt unberührt.`r`n" +
           "Nur mit 'Ja' bestätigen, wenn das AD-Team die Objekte anschließend wieder aktivieren kann.`r`n`r`nTrotzdem löschen?"
    $answer = [System.Windows.Forms.MessageBox]::Show($msg, 'AlwaysOnSetup – AD-Computerobjekte betroffen',
        [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
    return ($answer -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Write-VcoDisabledHint {
    # Beim Löschen einer Netzwerknamen-Ressource deaktiviert der Cluster das zugehörige
    # AD-Computerobjekt. Ein neuer Listener mit dem Namen scheitert dann mit 0x533
    # ("account is currently disabled"), bis das AD-Team es wieder aktiviert (oder löscht).
    param([string[]]$Names, [System.Windows.Forms.RichTextBox]$Rtb)
    $n = @($Names | Where-Object { $_ } | Sort-Object -Unique)
    if ($n.Count -eq 0) { return }
    $cno = try { (Get-Cluster -ErrorAction Stop).Name } catch { '<Clustername>' }
    $script:vcoToEnable = @(@($script:vcoToEnable) + $n | Sort-Object -Unique)
    Write-RtfWarn -Rtb $Rtb -Msg "  AD-Team: Computerobjekt(e) $($n -join ', ') aktivieren oder löschen. Das Cluster-Konto '$cno`$' braucht Vollzugriff darauf (bzw. 'Computerobjekte erstellen' in der OU)."
    Write-RtfWarn -Rtb $Rtb -Msg "  Grund: Beim Entfernen der Cluster-Ressource deaktiviert der Cluster das AD-Objekt; ein Listener mit diesem Namen scheitert sonst mit 0x533."
}

# ---------------------------------------------------------------------------
# Vorabprüfung vor jeder Änderung: AG-Name, Listener-Name/-IP/-Maske gegen den Cluster
# ---------------------------------------------------------------------------
function ConvertTo-IPv4Number {
    param([string]$Address)
    $bytes = ([System.Net.IPAddress]::Parse($Address.Trim())).GetAddressBytes()
    [Array]::Reverse($bytes)
    return [int64][BitConverter]::ToUInt32($bytes, 0)
}

function Test-IPv4InSubnet {
    # $true, wenn $Address im Netz $Network/$Mask liegt
    param([string]$Address, [string]$Network, [string]$Mask)
    try {
        $maskNum = ConvertTo-IPv4Number $Mask
        return ((ConvertTo-IPv4Number $Address) -band $maskNum) -eq ((ConvertTo-IPv4Number $Network) -band $maskNum)
    } catch { return $false }
}

function Get-ShortHostName {
    param([string]$HostName)
    return "$HostName".Split('.')[0].Trim().ToLowerInvariant()
}

function Get-ClusterNetworkRoleText {
    param([int]$Role)
    switch ($Role) { 0 { 'None' } 1 { 'ClusterOnly' } 2 { 'ClientOnly' } 3 { 'ClusterAndClient' } default { "$Role" } }
}

function Get-ClusterObjectName {
    # OwnerGroup/ResourceType sind je nach Version Objekt oder String
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -isnot [string] -and $Value.PSObject.Properties['Name']) { return "$($Value.Name)".Trim() }
    return "$Value".Trim()
}

function Resolve-ListenerDnsAddress {
    # IPv4-Adressen des Listener-Namens laut DNS (leer, wenn kein Eintrag). Nur lesend.
    param([string]$Name)
    if (-not "$Name".Trim()) { return @() }
    try {
        return @([System.Net.Dns]::GetHostAddresses("$Name".Trim()) |
            Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
            ForEach-Object { $_.IPAddressToString } | Sort-Object -Unique)
    } catch { return @() }
}

function Get-ClusterClientNetwork {
    # Client-fähige Cluster-Netze als einfache Objekte (Address, Mask, Role); leer bei Fehler
    try {
        return @(Get-ClusterNetwork -ErrorAction Stop | Where-Object { [int]$_.Role -band 2 } | ForEach-Object {
            [pscustomobject]@{ Address = "$($_.Address)".Trim(); Mask = "$($_.AddressMask)".Trim(); Role = [int]$_.Role }
        })
    } catch { return @() }
}

function Select-ListenerAddress {
    # Erste Adresse, die in einem der Netze liegt, samt Maske dieses Netzes; sonst $null. Rein.
    param([string[]]$Addresses, [object[]]$Networks)
    foreach ($addr in @($Addresses)) {
        foreach ($net in @($Networks)) {
            if (Test-IPv4InSubnet $addr $net.Address $net.Mask) {
                return [pscustomobject]@{ IP = $addr; Mask = $net.Mask; Network = $net.Address }
            }
        }
    }
    return $null
}

function Update-ListenerIpFromDns {
    # Listener-Name eingetragen: IP und Maske aus DNS + Cluster-Netz übernehmen. Eine von Hand
    # eingetragene IP wird nie überschrieben, nur bei Abweichung gewarnt.
    param($Config, [string]$AutoIP, [System.Windows.Forms.RichTextBox]$Rtb)
    $name    = "$($Config.ListenerName)".Trim()
    $current = "$($Config.ListenerIP)".Trim()
    $isAuto  = $current -and $current -eq $AutoIP
    if (-not $name) { return $AutoIP }
    $addrs = @(Resolve-ListenerDnsAddress $name)
    $pick  = if ($addrs.Count -gt 0) { Select-ListenerAddress -Addresses $addrs -Networks @(Get-ClusterClientNetwork) } else { $null }
    if (-not $pick) {
        if ($addrs.Count -eq 0) {
            Write-RtfInfo -Rtb $Rtb -Msg "  Kein DNS-Eintrag für '$name' – Listener-IP und Maske manuell eintragen (Angabe des AD-/Netzwerk-Teams)."
        } else {
            Write-RtfWarn -Rtb $Rtb -Msg "  DNS: '$name' -> $($addrs -join ', '), liegt in keinem Client-Netz des Clusters – nicht übernommen. Mit dem AD-/Netzwerk-Team klären."
        }
        if ($isAuto) {
            # automatisch gesetzte IP gehörte zum vorherigen Namen: nicht stehen lassen
            $Config.ListenerIP = ''
            Write-RtfWarn -Rtb $Rtb -Msg "  Bisher automatisch gesetzte Listener-IP $current entfernt (gehörte zum vorherigen Namen)."
            return ''
        }
        return $AutoIP
    }
    if (-not $current -or $isAuto) {
        $Config.ListenerIP         = $pick.IP
        $Config.ListenerSubnetMask = $pick.Mask
        Write-RtfSuccess -Rtb $Rtb -Msg "  Listener-IP aus DNS übernommen: '$name' -> $($pick.IP), Maske $($pick.Mask) (Cluster-Netz $($pick.Network))."
        return $pick.IP
    }
    if ($current -ne $pick.IP) {
        Write-RtfWarn -Rtb $Rtb -Msg "  DNS: '$name' -> $($pick.IP), eingetragen ist $current. Bitte prüfen, welche IP das AD-/Netzwerk-Team vergeben hat."
    }
    return $AutoIP
}

function Get-AgPreflightClusterState {
    # Liest Cluster, Nodes, Netze und alle Rollen (mit AG-Kennung, Netzwerknamen, IPs). Nur lesend.
    $state = @{ ClusterName = ''; Nodes = @(); Networks = @(); Roles = @(); IpResponds = $false; AdStatus = 'unknown'; ToldMapNames = @() }
    # AG-Namen, die sich der Cluster gemerkt hat (Cluster-Hive, auf allen Nodes gleich)
    $toldMap = Get-Item -Path 'HKLM:\Cluster\HadrAgNameToldMap' -ErrorAction SilentlyContinue
    if ($toldMap) { $state.ToldMapNames = @($toldMap.GetValueNames()) }
    $state.ClusterName = "$((Get-Cluster -ErrorAction Stop).Name)".Trim()
    $state.Nodes       = @(Get-ClusterNode -ErrorAction Stop | ForEach-Object { "$($_.Name)".Trim() })
    $state.Networks    = @(Get-ClusterNetwork -ErrorAction Stop | ForEach-Object {
        [pscustomobject]@{ Name = "$($_.Name)"; Address = "$($_.Address)".Trim(); Mask = "$($_.AddressMask)".Trim(); Role = [int]$_.Role }
    })
    $roleMap = @{}
    foreach ($grp in @(Get-ClusterGroup -ErrorAction Stop)) {
        $gn = Get-ClusterObjectName $grp
        $roleMap[$gn] = [pscustomobject]@{ Name = $gn; IsAg = $false; DnsNames = @(); IPs = @() }
    }
    foreach ($res in @(Get-ClusterResource -ErrorAction Stop)) {
        $gn = Get-ClusterObjectName $res.OwnerGroup
        if (-not $roleMap.ContainsKey($gn)) { $roleMap[$gn] = [pscustomobject]@{ Name = $gn; IsAg = $false; DnsNames = @(); IPs = @() } }
        $role = $roleMap[$gn]
        switch (Get-ClusterObjectName $res.ResourceType) {
            'SQL Server Availability Group' { $role.IsAg = $true }
            'Network Name' {
                $dns = (Get-ClusterParameter -InputObject $res -Name DnsName -ErrorAction SilentlyContinue).Value
                if (-not $dns) { $dns = "$($res.Name)" }
                $role.DnsNames = @($role.DnsNames) + "$dns".Trim()
            }
            'IP Address' {
                $addr = (Get-ClusterParameter -InputObject $res -Name Address -ErrorAction SilentlyContinue).Value
                if ($addr) { $role.IPs = @($role.IPs) + "$addr".Trim() }
            }
        }
    }
    $state.Roles = @($roleMap.Values)
    return $state
}

function Test-AgPreflightRule {
    # Reine Regelprüfung (kein Cluster-/Netzzugriff): gibt die blockierenden Fehler zurück.
    param($Config, [hashtable]$State)
    $problems = [System.Collections.Generic.List[string]]::new()
    $agName   = "$($Config.AGName)".Trim()
    $lsnName  = "$($Config.ListenerName)".Trim()
    $lsnIp    = "$($Config.ListenerIP)".Trim()
    $lsnMask  = "$($Config.ListenerSubnetMask)".Trim()
    $lsnShort = Get-ShortHostName $lsnName

    $reserved = @(@($State.Nodes) + $State.ClusterName | ForEach-Object { Get-ShortHostName $_ } | Where-Object { $_ })
    if ($reserved -contains (Get-ShortHostName $agName)) {
        $problems.Add("AG-Name '$agName' ist ein Node bzw. der Clustername. Eigenen AG-Namen eintragen.")
    }
    if ($reserved -contains $lsnShort) {
        $problems.Add("Listener-Name '$lsnName' ist ein Node bzw. der Clustername. Den vom AD-Team vorbereiteten Listener-Namen eintragen.")
    }

    $ownRole = @($State.Roles | Where-Object { $_.Name -eq $agName }) | Select-Object -First 1
    if ($ownRole -and -not $ownRole.IsAg) {
        $problems.Add("Im Cluster gibt es schon eine Rolle '$agName', aber ohne Availability Group (Netzwerkname: $(@($ownRole.DnsNames) -join ', '); IP: $(@($ownRole.IPs) -join ', ')). Sie gehört nicht zu diesem Setup und wird nicht angefasst: anderen AG-Namen eintragen.")
    }
    if (-not $ownRole -and @($State.ToldMapNames) -contains $agName) {
        $problems.Add("Der Cluster hat den AG-Namen '$agName' noch in der Registry (HKLM:\Cluster\HadrAgNameToldMap), es gibt aber keine Rolle dazu: Rest einer früheren AG. " +
            "CREATE AVAILABILITY GROUP kann damit scheitern ('already exists'). Entweder anderen AG-Namen eintragen oder, wenn es die AG wirklich nicht mehr gibt, auf einem Node den Eintrag löschen: " +
            "Remove-ItemProperty -Path 'HKLM:\Cluster\HadrAgNameToldMap' -Name '$($agName -replace "'", "''")'")
    }

    foreach ($role in @($State.Roles)) {
        if ($role.Name -eq $agName -and $role.IsAg) { continue }   # eigene AG (Wiederholungslauf)
        $holdsName = @($role.DnsNames | ForEach-Object { Get-ShortHostName $_ }) -contains $lsnShort -and $reserved -notcontains $lsnShort
        if ($holdsName -and -not $role.IsAg) {
            # Client Access Point mit dem Listener-Namen: typisch, wenn zum vorbereiteten AD-Objekt
            # zusätzlich ein CAP im Cluster angelegt wurde. SQL legt den Netzwerknamen beim
            # ADD LISTENER selbst in der AG-Rolle an; solange der CAP Name/IP hält, scheitert das.
            $capIps = if (@($role.IPs).Count -gt 0) { "IP $(@($role.IPs) -join ', ')" } else { 'ohne IP' }
            $problems.Add("Der Listener-Name '$lsnName' ist bereits als Client Access Point im Cluster angelegt (Rolle '$($role.Name)', $capIps, keine Availability Group). " +
                "SQL Server legt den Netzwerknamen beim ADD LISTENER selbst an; für den Listener darf es nur das AD-Computerobjekt geben, keinen Client Access Point. " +
                "Vorgehen: 1) Rolle '$($role.Name)' nach Absprache im Failovercluster-Manager löschen (das Tool löscht sie nicht). " +
                "2) Dabei deaktiviert der Cluster das AD-Objekt '$lsnName': AD-Team aktiviert es wieder und gibt dem Cluster-Konto '$($State.ClusterName)`$' Vollzugriff. " +
                "3) Tool erneut starten.")
            continue   # IP des CAP ist in dieser Meldung schon genannt
        }
        if ($role.Name -eq $agName) { continue }                   # oben schon gemeldet
        if ($holdsName) {
            $problems.Add("Listener-Name '$lsnName' gehört bereits zur Availability Group '$($role.Name)'. Für die neue AG einen eigenen, vom AD-Team vorbereiteten Listener-Namen eintragen.")
        }
        if (@($role.IPs) -contains $lsnIp) {
            $problems.Add("Listener-IP $lsnIp gehört bereits zur Cluster-Rolle '$($role.Name)' (sonst WSFC-Fehler 5057). Die vom AD-/Netzwerk-Team vergebene, freie IP eintragen.")
        }
    }

    $netList = (@($State.Networks) | ForEach-Object { "$($_.Address)/$($_.Mask) ($(Get-ClusterNetworkRoleText $_.Role))" }) -join ', '
    $hit = @($State.Networks | Where-Object { Test-IPv4InSubnet $lsnIp $_.Address $_.Mask }) | Select-Object -First 1
    if (-not $hit) {
        $problems.Add("Listener-IP $lsnIp liegt in keinem Cluster-Netz (vorhanden: $netList). Der Cluster lehnt den Listener sonst mit WSFC-Fehler 5894 ab. IP mit dem Netzwerk-Team klären.")
    } else {
        if (-not ($hit.Role -band 2)) {
            $problems.Add("Cluster-Netz $($hit.Address)/$($hit.Mask) ist nicht für Clients freigegeben (Role $(Get-ClusterNetworkRoleText $hit.Role)). Ein Listener ist dort nicht möglich: Cluster-Team fragen.")
        }
        if ($lsnMask -ne $hit.Mask) {
            $problems.Add("Subnetzmaske $lsnMask passt nicht zum Cluster-Netz $($hit.Address)/$($hit.Mask). Richtig ist $($hit.Mask) (sonst WSFC-Fehler 5894).")
        }
    }

    if ($State.IpResponds) {
        $problems.Add("Listener-IP $lsnIp antwortet auf Ping, gehört aber zu keiner Cluster-Rolle: die IP ist im Netz schon belegt. Freie IP beim Netzwerk-Team anfordern.")
    }

    $ownListener = $ownRole -and $ownRole.IsAg -and (@($ownRole.DnsNames | ForEach-Object { Get-ShortHostName $_ }) -contains $lsnShort)
    if ($State.AdStatus -eq 'disabled' -and -not $ownListener) {
        $problems.Add("AD-Computerobjekt '$lsnName' ist deaktiviert. AD-Team: Objekt aktivieren und dem Cluster-Konto '$($State.ClusterName)`$' Vollzugriff darauf geben. Sonst wird die AG angelegt, der Listener scheitert aber mit 0x533.")
    }
    return $problems.ToArray()
}

function Invoke-AgSetupPreflight {
    # Läuft beim Klick auf OK, bevor irgendetwas geändert wird. Gibt die blockierenden Fehler zurück.
    param($Config, [System.Windows.Forms.RichTextBox]$Rtb)
    Write-RtfSection -Rtb $Rtb -Msg 'Vorabprüfung: AG-Name, Listener-Name, -IP und -Maske gegen den Cluster'
    try {
        $state = Get-AgPreflightClusterState
    } catch {
        $msg = "Cluster nicht lesbar, Vorabprüfung nicht möglich: $($_.Exception.Message)"
        Write-RtfError -Rtb $Rtb -Msg "  $msg"
        return $msg
    }
    $lsnIp   = "$($Config.ListenerIP)".Trim()
    $ipOwned = @($state.Roles | Where-Object { @($_.IPs) -contains $lsnIp }).Count -gt 0
    if (-not $ipOwned) {
        $state.IpResponds = [bool](Test-Connection -ComputerName $lsnIp -Count 1 -Quiet -ErrorAction SilentlyContinue)
    }
    $state.AdStatus = Test-ListenerAdObject -Name "$($Config.ListenerName)".Trim() -Rtb $Rtb
    # Nur Hinweis, kein Abbruch: ein veralteter DNS-Eintrag wird vom Cluster beim Online-Schalten
    # aktualisiert, sofern er die Rechte dazu hat.
    $dnsAddrs = @(Resolve-ListenerDnsAddress "$($Config.ListenerName)")
    if ($dnsAddrs.Count -gt 0 -and $dnsAddrs -notcontains $lsnIp) {
        Write-RtfWarn -Rtb $Rtb -Msg "  Hinweis: DNS-Eintrag '$($Config.ListenerName)' zeigt auf $($dnsAddrs -join ', '), eingetragen ist $lsnIp. Bitte prüfen, welche IP vergeben ist."
    }
    $problems = @(Test-AgPreflightRule -Config $Config -State $state)
    if ($problems.Count -eq 0) {
        Write-RtfSuccess -Rtb $Rtb -Msg "  Vorabprüfung bestanden: AG '$($Config.AGName)', Listener '$($Config.ListenerName)' $lsnIp/$($Config.ListenerSubnetMask)."
    } else {
        foreach ($p in $problems) { Write-RtfError -Rtb $Rtb -Msg "  $p" }
        Write-RtfError -Rtb $Rtb -Msg "  Setup NICHT gestartet, es wurde nichts geändert."
    }
    return $problems
}

function Test-ListenerAdObject {
    # Read-only-Vorabprüfung des vom AD-Team vorbereiteten Computerobjekts (Listener-Name).
    # Aktiv -> wird einfach verwendet, es wird nichts gelöscht oder geändert.
    # Deaktiviert -> der Listener scheiterte später mit 0x533: jetzt melden, AD-Team aktiviert.
    # Kein AD / nicht gefunden / keine Rechte -> still überspringen (kein Abbruch).
    # Gibt 'enabled', 'disabled' oder 'unknown' zurück. Braucht kein AD-Modul (ADSI).
    param([string]$Name, [System.Windows.Forms.RichTextBox]$Rtb)
    if (-not $Name) { return 'unknown' }
    try {
        $safe = $Name -replace '[\\*()\x00/]', ''
        $searcher = [adsisearcher]"(&(objectCategory=computer)(sAMAccountName=$safe`$))"
        $searcher.PropertiesToLoad.Add('userAccountControl') | Out-Null
        $hit = $searcher.FindOne()
        if (-not $hit) {
            Write-RtfInfo -Rtb $Rtb -Msg "  AD-Computerobjekt '$Name' nicht gefunden (oder nicht lesbar) – der Cluster legt es beim Listener-Anlegen an, falls er das Recht hat."
            return 'unknown'
        }
        $uac = [int]$hit.Properties['useraccountcontrol'][0]
        if ($uac -band 2) {
            Write-RtfWarn -Rtb $Rtb -Msg "  AD-Computerobjekt '$Name' ist DEAKTIVIERT. AD-Team: bitte aktivieren, sonst scheitert der Listener mit 0x533."
            return 'disabled'
        }
        Write-RtfSuccess -Rtb $Rtb -Msg "  Vom AD-Team vorbereitetes Computerobjekt '$Name' ist aktiv – wird verwendet, es wird nichts gelöscht."
        return 'enabled'
    } catch {
        Write-RtfInfo -Rtb $Rtb -Msg "  AD-Computerobjekt '$Name' nicht prüfbar ($($_.Exception.Message)) – übersprungen."
        return 'unknown'
    }
}

function Set-SqlLoginMode {
    # LoginMode 1 = nur Windows-Auth, 2 = Mixed-Mode. Ändert die Registry der Instanz und
    # startet den Dienst samt abhängiger Dienste (SQL Agent) neu. Gibt den alten Wert zurück.
    # Erst ohne WinRM (T-SQL + Dienststeuerungs-Manager), PSRemoting nur als Fallback.
    # Scheitert der Neustart, wird der alte Wert zurückgeschrieben (kein halber Zustand).
    param($Node, [int]$LoginMode, $SqlCred, [System.Windows.Forms.RichTextBox]$Rtb, [switch]$Restart)
    $parts    = Get-SqlInstanceParts $Node.SqlInstance
    $hostName = if ($Node.Hostname) { $Node.Hostname } else { ($Node.SqlInstance -split '\\')[0] }

    $via = 'T-SQL'
    try {
        $old = Set-SqlLoginModeTsql -SqlInstance $Node.SqlInstance -LoginMode $LoginMode -SqlCred $SqlCred
    } catch {
        $tsqlErr = $_
        try {
            $old = Set-SqlLoginModeRemoting -Node $Node -LoginMode $LoginMode
            $via = 'PSRemoting'
        } catch {
            throw "per T-SQL: $tsqlErr | per PSRemoting: $_"
        }
    }
    # $Restart: Registry stimmt schon, die laufende Instanz aber noch nicht (Neustart fehlt)
    if ($old -eq $LoginMode -and -not $Restart) { return $old }

    Write-RtfInfo -Rtb $Rtb -Msg "  $($Node.SqlInstance): LoginMode $old -> $LoginMode ($via), Dienst-Neustart ($($parts.Service)) ..."
    try {
        Restart-SqlService -ComputerName $hostName -ServiceName $parts.Service -Rtb $Rtb
    } catch {
        $restartErr = "$_"
        try {
            if ($via -eq 'T-SQL') { Set-SqlLoginModeTsql -SqlInstance $Node.SqlInstance -LoginMode $old -SqlCred $SqlCred | Out-Null }
            else { Set-SqlLoginModeRemoting -Node $Node -LoginMode $old | Out-Null }
        } catch {
            throw "$restartErr. LoginMode steht in der Registry auf $LoginMode, Zurücksetzen auf $old fehlgeschlagen – $_"
        }
        throw "$restartErr. LoginMode wieder auf $old gesetzt."
    }
    if (-not (Wait-SqlInstanceReady -SqlInstance $Node.SqlInstance -SqlCred $SqlCred)) {
        # Z.B. Node per Windows-Auth gar nicht erreichbar: Neustart ist erfolgt, nur nicht prüfbar
        Write-RtfWarn -Rtb $Rtb -Msg "  $($Node.SqlInstance): Bereitschaft nach Neustart nicht bestätigt (2 Minuten) – Dienst wurde neu gestartet."
    }
    return $old
}

function Enable-SqlMixedMode {
    # Gibt die Instanzen zurück, auf denen Mixed-Mode NICHT eingeschaltet werden konnte.
    param(
        [object[]]$Nodes,
        [System.Windows.Forms.RichTextBox]$Rtb
    )
    $failed = @()
    foreach ($nc in $Nodes) {
        # Vorabprüfung per T-SQL (laufender Modus): bereits Mixed-Mode -> nichts zu tun, auch
        # wenn der Node von Hand umgestellt wurde und WinRM nicht geht. Ohne Windows-Anmeldung
        # bleibt der Modus unbekannt, dann entscheidet Set-SqlLoginMode (ggf. per PSRemoting).
        $winOnly = $null
        try {
            $winOnly = (Invoke-DbaQuery -SqlInstance $nc.SqlInstance -EnableException `
                -Query "SELECT CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int) AS v").v
        } catch { Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Anmeldemodus per T-SQL nicht prüfbar (keine Windows-Anmeldung)." }
        if ($winOnly -eq 0) {
            Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Mixed-Mode bereits aktiv – OK."
            continue
        }
        try {
            # Registry schon auf 2, Instanz läuft aber noch mit nur Windows-Auth -> nur Neustart fehlt
            $old = Set-SqlLoginMode -Node $nc -LoginMode 2 -SqlCred $null -Rtb $Rtb -Restart:($winOnly -eq 1)
            if ($old -ne 2) {
                $script:mixedModeChanged += $nc
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Mixed-Mode für das Setup aktiviert (wird am Ende zurückgestellt)."
            } elseif ($winOnly -eq 1) {
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Mixed-Mode war bereits eingetragen, fehlender Neustart nachgeholt."
            } else {
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Mixed-Mode bereits aktiv – OK."
            }
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Mixed-Mode konnte nicht aktiviert werden – $_"
            $failed += $nc.SqlInstance
        }
    }
    return ,$failed
}

function Restore-SqlLoginMode {
    # Stellt Nodes, auf denen das Tool Mixed-Mode eingeschaltet hat, auf nur Windows-Auth
    # zurück. Secondaries zuerst, Primary zuletzt: dessen Neustart löst bei automatischem
    # Failover einen Rollenwechsel aus – danach wird die AG auf den Primary zurückgeholt.
    param([string]$AGName, [string]$PrimaryInstance, [System.Windows.Forms.RichTextBox]$Rtb)
    if (@($script:mixedModeChanged).Count -eq 0) { return }

    Write-RtfSection -Rtb $Rtb -Msg 'Cleanup: Authentifizierung auf nur Windows-Auth zurückstellen'
    $ordered = @($script:mixedModeChanged | Where-Object { $_.SqlInstance -ne $PrimaryInstance }) +
               @($script:mixedModeChanged | Where-Object { $_.SqlInstance -eq $PrimaryInstance })
    $primaryRestarted = $false
    foreach ($nc in $ordered) {
        try {
            Set-SqlLoginMode -Node $nc -LoginMode 1 -SqlCred $null -Rtb $Rtb | Out-Null
            Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): nur Windows-Auth wiederhergestellt."
            if ($nc.SqlInstance -eq $PrimaryInstance) { $primaryRestarted = $true }
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Zurückstellen fehlgeschlagen – $_"
            Write-RtfError -Rtb $Rtb -Msg "  MANUELL: Server-Eigenschaften → Sicherheit → 'Windows-Authentifizierungsmodus', dann Dienst neu starten"
        }
    }
    $script:mixedModeChanged = @()

    if (-not ($primaryRestarted -and $AGName)) { return }

    # AG auf den ursprünglichen Primary zurückholen, falls der Neustart ein Failover ausgelöst hat
    try {
        $deadline = (Get-Date).AddSeconds(120)
        while ((Get-Date) -lt $deadline) {
            $st = Invoke-DbaQuery -SqlInstance $PrimaryInstance -EnableException -Query @"
SELECT ars.role_desc AS role, ars.synchronization_health_desc AS health
FROM sys.dm_hadr_availability_replica_states ars
JOIN sys.availability_groups ag ON ag.group_id = ars.group_id
WHERE ag.name = N'$AGName' AND ars.is_local = 1
"@
            if ($st -and $st.role -eq 'PRIMARY') {
                Write-RtfSuccess -Rtb $Rtb -Msg "  '$PrimaryInstance' ist Primary der AG '$AGName'."
                return
            }
            if ($st -and $st.role -eq 'SECONDARY' -and $st.health -eq 'HEALTHY') {
                Write-RtfInfo -Rtb $Rtb -Msg "  Neustart hat ein Failover ausgelöst – AG '$AGName' wird auf '$PrimaryInstance' zurückgeholt ..."
                Invoke-DbaQuery -SqlInstance $PrimaryInstance -EnableException -Query "ALTER AVAILABILITY GROUP [$AGName] FAILOVER;"
                Write-RtfSuccess -Rtb $Rtb -Msg "  AG '$AGName' wieder auf '$PrimaryInstance'."
                return
            }
            Start-Sleep -Seconds 5
        }
        Write-RtfWarn -Rtb $Rtb -Msg "  '$PrimaryInstance' ist nach 2 Minuten nicht Primary bzw. nicht synchron. Bitte Rolle prüfen; zurückholen auf '$PrimaryInstance' mit: ALTER AVAILABILITY GROUP [$AGName] FAILOVER;"
    } catch {
        Write-RtfWarn -Rtb $Rtb -Msg "  Rolle der AG '$AGName' nicht prüfbar – $_. Bitte prüfen; zurückholen auf '$PrimaryInstance' mit: ALTER AVAILABILITY GROUP [$AGName] FAILOVER;"
    }
}

function Initialize-SetupCredential {
    param(
        [string]$PrimaryInstance,
        [object[]]$AllNodes,
        [string]$AuthMode = 'Auto',
        [System.Windows.Forms.RichTextBox]$Rtb
    )

    # Windows-Auth auf ALLEN Nodes testen und das Anmeldeverfahren ermitteln.
    # Eine erfolgreiche Windows-Anmeldung reicht allein nicht: ohne SPNs faellt sie
    # still auf NTLM zurueck. Fuer entfernte Nodes wird deshalb KERBEROS verlangt,
    # sonst laeuft das Setup ueber ein temporaeres SQL-Login. Die Verbindung zum
    # lokalen Node ist immer NTLM und zaehlt nicht.
    $failedNodes = @()
    $ntlmNodes   = @()
    $mmManual    = @()   # Nodes, auf denen Mixed-Mode von Hand aktiviert werden muss
    foreach ($nc in $AllNodes) {
        try {
            $scheme = (Invoke-DbaQuery -SqlInstance $nc.SqlInstance -EnableException `
                -Query 'SELECT auth_scheme FROM sys.dm_exec_connections WHERE session_id = @@SPID').auth_scheme
            $isLocal = (($nc.Hostname -split '\.')[0]) -eq $env:COMPUTERNAME
            if ($scheme -eq 'KERBEROS' -or $isLocal) {
                $hint = if ($isLocal -and $scheme -ne 'KERBEROS') { "$scheme, lokaler Node" } else { $scheme }
                Write-RtfInfo -Rtb $Rtb -Msg "  Windows-Auth '$($nc.SqlInstance)': OK ($hint)"
            } else {
                Write-RtfWarn -Rtb $Rtb -Msg "  Windows-Auth '$($nc.SqlInstance)': nur $scheme – kein Kerberos (SPNs fehlen?)"
                $ntlmNodes += $nc.SqlInstance
            }
        } catch {
            Write-RtfWarn -Rtb $Rtb -Msg "  Windows-Auth '$($nc.SqlInstance)': fehlgeschlagen – $_"
            $failedNodes += $nc.SqlInstance
        }
    }

    if ($failedNodes.Count -eq 0 -and $ntlmNodes.Count -eq 0 -and $AuthMode -ne 'SQL-Login') {
        Write-RtfInfo -Rtb $Rtb -Msg "Authentifizierung: Windows-Auth (Kerberos) auf allen Nodes OK"
        return $null   # kein SQL-Login nötig
    }

    if ($AuthMode -eq 'SQL-Login') {
        Write-RtfInfo -Rtb $Rtb -Msg "Authentifizierung: Setup-Modus 'SQL-Login' gewählt – Setup läuft über temporäres SQL-Login."
    } elseif ($ntlmNodes.Count -gt 0) {
        Write-RtfWarn -Rtb $Rtb -Msg "Authentifizierung: Kerberos nicht verfügbar – Setup läuft über temporäres SQL-Login."
    }

    # Login-Name und Passwort generieren (automatischer und manueller Weg nutzen dieselben Werte)
    $loginName = 'AGSetup_' + ([System.Guid]::NewGuid().ToString('N').Substring(0,8))
    $loginPwd  = New-RandomPassword
    $script:logSecrets.Add($loginPwd)
    $secPwd    = ConvertTo-SecureString $loginPwd -AsPlainText -Force
    $loginCred = New-Object System.Management.Automation.PSCredential($loginName, $secPwd)
    $allInstances = @($AllNodes | ForEach-Object { $_.SqlInstance })

    # ------------------------------------------------------------------
    # Automatisch: alle Nodes per Windows-Auth erreichbar (auch NTLM) ->
    # temporäres SQL-Login selbst anlegen und damit weiterarbeiten.
    # ------------------------------------------------------------------
    if ($failedNodes.Count -eq 0) {
        Write-RtfSection -Rtb $Rtb -Msg 'Temporäres SQL-Login anlegen'
        try {
            # Mixed-Mode ist Voraussetzung für die SQL-Anmeldung
            $winOnly = @($AllNodes | Where-Object {
                (Invoke-DbaQuery -SqlInstance $_.SqlInstance -EnableException `
                    -Query "SELECT CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int) AS v").v -eq 1
            })
            if ($winOnly.Count -gt 0) {
                Write-RtfInfo -Rtb $Rtb -Msg "  Nur Windows-Auth auf: $(($winOnly | ForEach-Object { $_.SqlInstance }) -join ', ') – Mixed-Mode wird für das Setup aktiviert."
                $mmFailed = Enable-SqlMixedMode -Nodes $winOnly -Rtb $Rtb
                if ($mmFailed.Count -gt 0) {
                    $mmManual = $mmFailed
                    throw "Mixed-Mode nicht automatisch aktivierbar auf: $($mmFailed -join ', ')"
                }
            }

            # PBM-Policy (On-Change: Prevent) rollt CREATE LOGIN ... FROM WINDOWS und
            # CHECK_POLICY = OFF per Trigger zurück. Das Setup-Login selbst ist mit
            # CHECK_POLICY = ON policy-konform; die Policy bleibt trotzdem bis zum Cleanup
            # aus, damit Schritt 4 das Windows-Login des Dienstkontos anlegen kann.
            Set-PbmPolicy -Enable $false -Nodes $AllNodes -SqlCred $null -Rtb $Rtb

            $script:setupLoginName  = $loginName
            $script:setupLoginNodes = $allInstances
            $createSql = @"
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$loginName')
BEGIN
    CREATE LOGIN [$loginName] WITH PASSWORD = '$loginPwd',
        CHECK_POLICY = ON, CHECK_EXPIRATION = OFF;
    ALTER SERVER ROLE [sysadmin] ADD MEMBER [$loginName];
END
"@
            foreach ($nc in $AllNodes) {
                Invoke-DbaQuery -SqlInstance $nc.SqlInstance -EnableException -Query $createSql
                # Connect-DbaInstance kennt kein -EnableException (wirft bei Fehlern ohnehin)
                $testConn = Connect-DbaInstance -SqlInstance $nc.SqlInstance -SqlCredential $loginCred -ErrorAction Stop
                $testConn.ConnectionContext.Disconnect()
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Login '$loginName' angelegt, SQL-Anmeldung OK."
            }
            $script:setupLoginCred = $loginCred
            return $loginCred
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  Automatisches Anlegen fehlgeschlagen – $_"
            Write-RtfWarn  -Rtb $Rtb -Msg "  Weiter mit manuellem Anlegen."
        }
    }

    # ------------------------------------------------------------------
    # Manuell: mindestens ein Node nicht per Windows-Auth erreichbar.
    # ------------------------------------------------------------------
    Write-RtfSection -Rtb $Rtb -Msg 'Manuelle Aktion erforderlich: SQL-Login anlegen'
    if ($failedNodes.Count -gt 0) {
        Write-RtfWarn -Rtb $Rtb -Msg "  Folgende Nodes sind per Windows-Auth nicht erreichbar:"
        foreach ($n in $failedNodes) {
            Write-RtfWarn -Rtb $Rtb -Msg "    – $n"
        }
        # Mixed-Mode auf ALLEN Nodes prüfen (das Login wird überall gebraucht) und bei Bedarf
        # aktivieren: per T-SQL, wo Windows-Auth geht, sonst per PSRemoting. Was nicht klappt,
        # wird unten als Handarbeit ausgegeben; 'Weiter' prüft die SQL-Anmeldung danach.
        Write-RtfInfo -Rtb $Rtb -Msg ""
        Write-RtfSection -Rtb $Rtb -Msg 'Mixed-Mode Authentifizierung prüfen'
        $mmManual = Enable-SqlMixedMode -Nodes $AllNodes -Rtb $Rtb
    }

    if ($mmManual.Count -gt 0) {
        Write-RtfInfo -Rtb $Rtb -Msg ""
        Write-RtfWarn -Rtb $Rtb -Msg "  Mixed-Mode bitte von Hand aktivieren auf: $($mmManual -join ', ')"
        Write-RtfWarn -Rtb $Rtb -Msg "    SSMS: Server-Eigenschaften → Sicherheit → 'SQL Server- und Windows-Authentifizierungsmodus', danach SQL-Dienst neu starten."
        Write-RtfWarn -Rtb $Rtb -Msg "    Diese Nodes stellt das Tool am Ende NICHT zurück – danach von Hand wieder auf 'Windows-Authentifizierungsmodus' stellen und neu starten."
    }

    Write-RtfInfo -Rtb $Rtb -Msg ""
    Write-RtfInfo -Rtb $Rtb -Msg "  Bitte auf ALLEN Nodes folgendes T-SQL als sysadmin ausführen:"
    Write-RtfInfo -Rtb $Rtb -Msg "  (z.B. per SSMS lokal auf dem jeweiligen Node oder per RDP)"
    Write-RtfInfo -Rtb $Rtb -Msg ""

    $createSql = @'
-- Policy temporär deaktivieren
EXEC msdb.dbo.sp_syspolicy_update_policy
    @name = N'{0}', @is_enabled = 0;

-- Temporäres Setup-Login anlegen
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = '{1}')
BEGIN
    CREATE LOGIN [{1}] WITH PASSWORD = '{2}',
        CHECK_POLICY = ON, CHECK_EXPIRATION = OFF;
    ALTER SERVER ROLE [sysadmin] ADD MEMBER [{1}];
END
'@ -f $script:pbmPolicyName, $loginName, $loginPwd

    Write-RtfLog -Rtb $Rtb -Message $createSql `
        -Color ([System.Drawing.Color]::FromArgb(180, 255, 180)) -Bold

    Write-RtfInfo -Rtb $Rtb -Msg ""
    Write-RtfWarn -Rtb $Rtb -Msg "  Nach Ausführung auf allen Nodes: Klick auf 'Weiter' um fortzufahren."
    Write-RtfWarn -Rtb $Rtb -Msg "  Login: $loginName   Passwort: $loginPwd"

    # Login-Daten für die Fortsetzung merken; das T-SQL oben deaktiviert die Policy auf allen Nodes
    $script:setupLoginName   = $loginName
    $script:setupLoginNodes  = $allInstances
    $script:setupLoginCred   = $loginCred
    $script:pbmDisabledNodes = $allInstances

    # T-SQL direkt in die Zwischenablage (RDP überträgt sie auf die Nodes)
    $script:setupLoginSql = $createSql
    Copy-SetupSqlToClipboard -Rtb $Rtb

    return '__WAIT__'   # Signal an den Caller: pausieren und auf Weiter warten
}

# ---------------------------------------------------------------------------
# Hilfsfunktion: Temporäres Setup-Login auf allen Nodes entfernen
# ---------------------------------------------------------------------------
function Remove-SetupCredential {
    param(
        [System.Management.Automation.PSCredential]$SqlCred,
        [System.Windows.Forms.RichTextBox]$Rtb
    )
    if (-not $script:setupLoginName) { return }

    # Policy zuerst wieder aktivieren, solange das temporäre Login noch anmelden kann
    # (sie prüft nur CREATE/ALTER LOGIN, das DROP danach blockiert sie nicht)
    Set-PbmPolicy -Enable $true -Nodes $script:setupLoginNodes -SqlCred $SqlCred -Rtb $Rtb

    Write-RtfInfo -Rtb $Rtb -Msg "  Temporäres Login '$($script:setupLoginName)' wird entfernt ..."
    # Ein Login mit offenen Sitzungen lässt sich nicht löschen ("currently logged in"), und
    # die eigenen gepoolten Verbindungen des Tools zählen mit: erst alle Sitzungen beenden.
    # Das Login kann sich nicht selbst löschen, deshalb zuerst per Windows-Auth.
    $dropQuery = @"
DECLARE @k nvarchar(max) = N'';
SELECT @k += N'KILL ' + CAST(session_id AS nvarchar(10)) + N';'
FROM sys.dm_exec_sessions WHERE login_name = N'$($script:setupLoginName)' AND session_id <> @@SPID;
EXEC (@k);
IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$($script:setupLoginName)')
    DROP LOGIN [$($script:setupLoginName)];
"@
    try { [System.Data.SqlClient.SqlConnection]::ClearAllPools() } catch { }
    try { [Microsoft.Data.SqlClient.SqlConnection]::ClearAllPools() } catch { }

    foreach ($instance in $script:setupLoginNodes) {
        $targetHost = ($instance -split '\\')[0]
        $errs = @()
        $removed = $false
        foreach ($attempt in @(@{ Cred = $null; Via = 'Windows-Auth' }, @{ Cred = $SqlCred; Via = 'temporäres Login' })) {
            if ($removed -or ($attempt.Via -ne 'Windows-Auth' -and -not $attempt.Cred)) { continue }
            try {
                Invoke-DbaQuery -SqlInstance $instance -SqlCredential $attempt.Cred -EnableException -Query $dropQuery
                Write-RtfSuccess -Rtb $Rtb -Msg "    '$instance': Login entfernt ($($attempt.Via))."
                $removed = $true
            } catch { $errs += "$($attempt.Via): $($_.Exception.Message)" }
        }

        if (-not $removed) {
            try {
                Invoke-Command -ComputerName $targetHost -ErrorAction Stop -ScriptBlock {
                    param($inst, $q)
                    sqlcmd -S $inst -E -b -Q $q 2>&1
                    if ($LASTEXITCODE -ne 0) { throw "sqlcmd Exit-Code $LASTEXITCODE" }
                } -ArgumentList $instance, $dropQuery | Out-Null
                Write-RtfSuccess -Rtb $Rtb -Msg "    '$instance': Login entfernt (via PSRemoting)."
            } catch {
                $errs += "PSRemoting: $($_.Exception.Message)"
                Write-RtfWarn -Rtb $Rtb -Msg "    '$instance': Login konnte nicht entfernt werden – $($errs -join ' | ')"
                Write-RtfWarn -Rtb $Rtb -Msg "    Bitte auf '$instance' als sysadmin ausführen: DROP LOGIN [$($script:setupLoginName)];"
            }
        }
    }

    $script:setupLoginName  = $null
    $script:setupLoginNodes = @()
}

# ---------------------------------------------------------------------------
# Hilfsfunktion: Zertifikat-basierte Endpoint-Authentifizierung
# Fallback wenn CREATE LOGIN FROM WINDOWS cross-domain nicht funktioniert.
# Jeder Node bekommt ein selbst-signiertes Zertifikat, tauscht es mit dem
# anderen Node aus – kein AD-Lookup nötig.
# ---------------------------------------------------------------------------
function _ConvertTo-AdminSharePath {
    # F:\Pfad\Datei auf Host X  ->  \\X\F$\Pfad\Datei (kein Join-Path: fremde Laufwerke)
    param([string]$ComputerName, [string]$LocalPath)
    return "\\$ComputerName\" + ($LocalPath -replace '^(\w):', '$1$')
}

function _Set-HadrEndpointCertAuth {
    param(
        [array]  $ActiveNodes,
        $SqlCred,
        $Rtb,
        [string] $PrimaryInstance
    )

    $certs = @{}   # Node -> Zertifikat-Infos

    # Phase 1: Master Key + Zertifikat auf jedem Node erstellen und exportieren.
    # Ablage im Standard-Backup-Verzeichnis der Instanz: dort darf das SQL-Dienstkonto
    # schreiben (unter C:\System liefert xp_create_subdir sonst Fehler 5).
    foreach ($nc in $ActiveNodes) {
        $bkDir = (Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $SqlCred -EnableException:$true `
            -Query "SELECT CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS nvarchar(4000)) AS p").p
        if (-not $bkDir -or $bkDir -is [System.DBNull]) {
            throw "$($nc.SqlInstance): Standard-Backup-Verzeichnis nicht ermittelbar."
        }
        $certDir  = $bkDir.TrimEnd('\') + '\HADR_Certs'
        $short    = ($nc.Hostname -split '\.')[0].ToUpper()
        $certName = "HADR_Cert_$short"
        $cerFile  = "$certDir\$certName.cer"
        $certs[$nc.SqlInstance] = @{ CertName = $certName; CerFile = $cerFile; CertDir = $certDir; Short = $short }

        Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Erstelle Zertifikat '$certName' ..."

        Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $SqlCred -EnableException:$true `
            -Query "EXEC xp_create_subdir N'$certDir'"
        # BACKUP CERTIFICATE bricht ab, wenn die Datei von einem früheren Lauf existiert
        Remove-Item -LiteralPath (_ConvertTo-AdminSharePath $nc.Hostname $cerFile) -Force -ErrorAction SilentlyContinue

        Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $SqlCred -EnableException:$true -Query @"
IF NOT EXISTS (SELECT 1 FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##')
    CREATE MASTER KEY ENCRYPTION BY PASSWORD = '$(New-RandomPassword)';
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = N'$certName')
    CREATE CERTIFICATE [$certName]
        WITH SUBJECT = 'AlwaysOn Endpoint Certificate $short',
        EXPIRY_DATE  = '2035-12-31';
BACKUP CERTIFICATE [$certName] TO FILE = N'$cerFile';
"@
        Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Zertifikat erstellt und exportiert nach '$cerFile'."
    }

    # Phase 2: Zertifikate kreuzweise importieren + Endpoint umstellen
    foreach ($nc in $ActiveNodes) {
        $myInfo = $certs[$nc.SqlInstance]

        # Endpoint auf eigenes Zertifikat umstellen
        Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $SqlCred -EnableException:$true `
            -Query "ALTER ENDPOINT [HADR_Endpoint] FOR DATABASE_MIRRORING (AUTHENTICATION = CERTIFICATE [$($myInfo.CertName)]);"
        Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Endpoint auf Zertifikat-Auth umgestellt."

        # Fremdzertifikate importieren
        foreach ($other in $ActiveNodes | Where-Object { $_.SqlInstance -ne $nc.SqlInstance }) {
            $otherInfo  = $certs[$other.SqlInstance]
            $loginName  = "HADR_Login_$($otherInfo.Short)"
            $userName   = "HADR_User_$($otherInfo.Short)"

            # Zertifikatdatei vom anderen Node in das eigene Zertifikat-Verzeichnis kopieren (UNC)
            $importFile = "$($myInfo.CertDir)\$($otherInfo.CertName).cer"
            $uncSrc = _ConvertTo-AdminSharePath $other.Hostname $otherInfo.CerFile
            $uncDst = _ConvertTo-AdminSharePath $nc.Hostname $importFile
            if (-not (Test-Path -LiteralPath $uncSrc)) { throw "Zertifikatdatei nicht erreichbar: $uncSrc" }
            if ($uncSrc -ne $uncDst) { Copy-Item -LiteralPath $uncSrc -Destination $uncDst -Force }

            Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $SqlCred -EnableException:$true -Query @"
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$loginName')
    CREATE LOGIN [$loginName] WITH PASSWORD = '$(New-RandomPassword)';
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'$userName')
    CREATE USER [$userName] FOR LOGIN [$loginName];
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = N'$($otherInfo.CertName)')
    CREATE CERTIFICATE [$($otherInfo.CertName)]
        AUTHORIZATION [$userName]
        FROM FILE = N'$importFile';
GRANT CONNECT ON ENDPOINT::[HADR_Endpoint] TO [$loginName];
"@
            Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Zertifikat von '$($other.SqlInstance)' importiert, CONNECT gesetzt."
        }
    }

    Write-RtfSuccess -Rtb $Rtb -Msg "  Zertifikat-basierte Endpoint-Authentifizierung auf allen Nodes konfiguriert."
}

# ---------------------------------------------------------------------------
# Haupt-Konfigurationsroutine
# ---------------------------------------------------------------------------
function Start-AlwaysOnConfiguration {
    param(
        [AgConfig]$Config,
        [System.Windows.Forms.RichTextBox]$Rtb,
        [System.Windows.Forms.Button]$BtnOK
    )

    $BtnOK.Enabled = $false

    # Aktive Nodes sammeln (wird für Initialize-SetupCredential benötigt)
    $activeNodes = @()
    foreach ($nc in @($Config.Node1, $Config.Node2, $Config.Node3)) {
        if ($nc -and $nc.SqlInstance) { $activeNodes += $nc }
    }
    $primaryInstance = $activeNodes[0].SqlInstance
    $secondaries     = @($activeNodes | Select-Object -Skip 1)

    Write-RtfSection -Rtb $Rtb -Msg "Konfiguration startet  –  Primary: $primaryInstance"

    # ------------------------------------------------------------------ #
    # Verbindungs-Credential automatisch ermitteln                        #
    # Windows-Auth OK → weiter. Fehlgeschlagen → Anwender-Aktion nötig.  #
    # ------------------------------------------------------------------ #
    $initResult = Initialize-SetupCredential -PrimaryInstance $primaryInstance -AllNodes $activeNodes -AuthMode $Config.AuthMode -Rtb $Rtb

    if ($initResult -is [System.Management.Automation.PSCredential]) {
        # Kein Kerberos (oder Modus 'SQL-Login'): temporäres SQL-Login wurde automatisch angelegt
        Invoke-AlwaysOnSteps -Config $Config -Rtb $Rtb -BtnOK $BtnOK -SqlCred $initResult
        return
    }

    if ($initResult -eq '__WAIT__') {
        # Anwender muss Login manuell anlegen → "Weiter"-Button einblenden
        $btnContinue.Visible = $true
        $btnContinue.Enabled = $true
        $btnCopySql.Visible  = $true
        $statusLabel.Text    = 'Bitte SQL-Login anlegen und dann "Weiter" klicken.'
        # Konfiguration wird durch den Weiter-Button-Handler fortgesetzt
        return
    }

    # Kerberos auf allen Nodes OK → direkt per Windows-Auth weitermachen
    Invoke-AlwaysOnSteps -Config $Config -Rtb $Rtb -BtnOK $BtnOK -SqlCred $null
}

# ---------------------------------------------------------------------------
# Alle Konfigurations-Schritte (1–9) – wird direkt oder nach Weiter-Klick aufgerufen
# ---------------------------------------------------------------------------
function Invoke-AlwaysOnSteps {
    param(
        [AgConfig]$Config,
        [System.Windows.Forms.RichTextBox]$Rtb,
        [System.Windows.Forms.Button]$BtnOK,
        [System.Management.Automation.PSCredential]$SqlCred
    )

    # Aktive Nodes und Primary aus Config ableiten
    $activeNodes = @()
    foreach ($nc in @($Config.Node1, $Config.Node2, $Config.Node3)) {
        if ($nc -and $nc.SqlInstance) { $activeNodes += $nc }
    }
    $primaryInstance = $activeNodes[0].SqlInstance
    $secondaries     = @($activeNodes | Select-Object -Skip 1)

    # ------------------------------------------------------------------ #
    # Cluster-Settings sichern (vor jeder Änderung)                       #
    # ------------------------------------------------------------------ #
    try {
        $settingsDir = 'C:\System\WinSrvLog\MSSQL'
        if (-not (Test-Path -LiteralPath $settingsDir)) {
            New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null
        }
        $settingsFile = Join-Path $settingsDir ("AlwaysOn_ClusterSettings_{0}.txt" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add('=' * 72)
        $lines.Add('AlwaysOn Setup – Cluster-Settings Sicherung')
        $lines.Add('Erstellt : ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $lines.Add('=' * 72)
        $lines.Add('')
        $lines.Add('AG-Konfiguration:')
        $lines.Add("  Cluster       : $($Config.ClusterName)")
        $lines.Add("  AG-Name       : $($Config.AGName)")
        $lines.Add("  Listener-Name : $($Config.ListenerName)")
        $lines.Add("  Listener-IP   : $($Config.ListenerIP)")
        $lines.Add("  Listener-Port : $($Config.ListenerPort)")
        $lines.Add("  Listener-Maske: $($Config.ListenerSubnetMask)")
        $lines.Add("  Endpoint-Port : $($Config.EndpointPort)")
        $lines.Add("  Failover-Modus: $($Config.FailoverMode)")
        $lines.Add("  Backup-Präf.  : $($Config.BackupPreference)")
        $lines.Add("  Test-DB       : $($Config.TestDatabase)")
        $lines.Add("  Backup-Share  : $($Config.BackupShare)")
        $lines.Add("  Service-Konto : $($Config.ServiceAccount)")
        $lines.Add('')
        $lines.Add('Nodes:')
        foreach ($nc in $activeNodes) {
            $lines.Add("  $($nc.SqlInstance)  |  Host: $($nc.Hostname)  |  AlwaysOn: $($nc.AlwaysOnStatus)")
        }
        $lines.Add('')
        $lines.Add('Cluster-Ressourcen (WSFC):')
        try {
            Get-ClusterGroup | ForEach-Object {
                $lines.Add("  Gruppe: $($_.Name.Trim())  |  Status: $($_.State)  |  Owner: $("$($_.OwnerNode.Name)".Trim())")
            }
        } catch { $lines.Add("  (nicht lesbar: $_)") }
        $lines.Add('')
        $lines.Add('Cluster-Nodes:')
        try {
            Get-ClusterNode | ForEach-Object {
                $lines.Add("  Node: $($_.Name.Trim())  |  Status: $($_.State)")
            }
        } catch { $lines.Add("  (nicht lesbar: $_)") }
        $lines.Add('')
        $lines.Add('=' * 72)

        $lines | Set-Content -LiteralPath $settingsFile -Encoding UTF8
        Write-RtfSuccess -Rtb $Rtb -Msg "Cluster-Settings gesichert: $settingsFile"
    } catch {
        Write-RtfWarn -Rtb $Rtb -Msg "Cluster-Settings konnten nicht gesichert werden: $_"
    }

     # ------------------------------------------------------------------ #
    # UPN-Konvertierung: user@domain.local  →  DOMAIN\user               #
    # Wird einmalig durchgeführt – alle Folgeschritte nutzen den          #
    # normalisierten DOMAIN\User-Format                                   #
    # ------------------------------------------------------------------ #
    # Original-UPN merken (fuer CREATE LOGIN Fallback bei Cross-Domain-Konten)
    $script:serviceAccountUpn = if ($Config.ServiceAccount -match '@') { $Config.ServiceAccount } else { $null }

    if ($Config.ServiceAccount -and $Config.ServiceAccount -match '@') {
        $upnUser   = $Config.ServiceAccount -replace '@.*$', ''
        $upnSuffix = $Config.ServiceAccount -replace '^[^@]+@', ''

        # NetBIOS-Domänenname der SERVICE-KONTO-Domäne ermitteln (nicht die des laufenden Users!)
        # Beispiel: SvcXY@bayernlb.sfinance.net -> NetBIOS-Name von bayernlb.sfinance.net = BLBMASTER
        $netBiosName = ''
        try {
            $domCtx  = New-Object System.DirectoryServices.ActiveDirectory.DirectoryContext(
                           'Domain', $upnSuffix)
            $adDomain    = [System.DirectoryServices.ActiveDirectory.Domain]::GetDomain($domCtx)
            $netBiosName = $adDomain.GetDirectoryEntry().Properties['name'].Value
            if (-not $netBiosName) { throw 'Leer' }
        } catch {
            # Fallback: NetBIOS per Get-ADDomain versuchen
            try {
                $netBiosName = (Get-ADDomain -Server $upnSuffix -ErrorAction Stop).NetBIOSName
            } catch {
                # Letzter Fallback: ersten Teil des UPN-Suffixes (unzuverlaessig)
                $netBiosName = ($upnSuffix -split '\.')[0].ToUpper()
                Write-RtfWarn -Rtb $Rtb -Msg "  NetBIOS-Name nicht ermittelbar – Fallback: '$netBiosName' (aus UPN-Suffix, moeglicherweise falsch)"
            }
        }

        $converted = "$netBiosName\$upnUser"
        Write-RtfInfo -Rtb $Rtb -Msg "  UPN '$($Config.ServiceAccount)' konvertiert: '$converted' (NetBIOS: $netBiosName)"
        $Config.ServiceAccount = $converted
    }


    # ------------------------------------------------------------------ #
    # 1. Service-Konto ändern – NUR wenn gegenüber dem eingelesenen      #
    #    Originalwert tatsächlich ein anderes Konto eingetragen wurde     #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg 'Schritt 1: SQL-Service-Konto prüfen'

    $accountChanged = (
        $Config.ServiceAccount -and
        $script:originalServiceAccount -and
        ($Config.ServiceAccount.Trim() -ne $script:originalServiceAccount.Trim())
    )

    # Nodes mit abweichendem Dienstkonto (Konto des ersten Nodes ist der Referenzwert, siehe Einlesen)
    $mismatch = [bool]$script:serviceAccountMismatch
    if ($mismatch) {
        Write-RtfWarn -Rtb $Rtb -Msg '  WARNUNG: Die Nodes laufen unter unterschiedlichen Dienstkonten:'
        foreach ($k in $script:nodeServiceAccounts.Keys) {
            Write-RtfWarn -Rtb $Rtb -Msg "    $k  ->  $($script:nodeServiceAccounts[$k])"
        }
    }

    if (-not $Config.ServiceAccount) {
        Write-RtfWarn -Rtb $Rtb -Msg '  Kein Service-Konto angegeben – Schritt übersprungen.'
    } elseif (-not $accountChanged -and -not $mismatch) {
        Write-RtfInfo -Rtb $Rtb -Msg "  Service-Konto '$($Config.ServiceAccount)' entspricht dem bereits eingetragenen Konto – kein Update erforderlich."
    } else {
        # Passwort-Prüfung nur wenn tatsächlich geschrieben wird
        if (-not $Config.ServicePassword) {
            if ($accountChanged) {
                Write-RtfError -Rtb $Rtb -Msg "  Neues Konto '$($Config.ServiceAccount)' angegeben, aber kein Passwort – Schritt übersprungen."
            } else {
                Write-RtfError -Rtb $Rtb -Msg "  Dienstkonten der Nodes weichen ab, aber kein Passwort für '$($Config.ServiceAccount)' angegeben – Angleich übersprungen. Replikation wird voraussichtlich an der Endpoint-Authentifizierung scheitern."
            }
        } else {
            $secPwd = ConvertTo-SecureString $Config.ServicePassword -AsPlainText -Force
            foreach ($nc in $activeNodes) {
                # Nur Abweichungs-Fall: Nodes, die schon auf dem Zielkonto laufen, nicht anfassen (kein Neustart)
                if (-not $accountChanged) {
                    $nodeAcct = $script:nodeServiceAccounts[$nc.Hostname]
                    if ($nodeAcct -and $nodeAcct.Trim() -ieq $Config.ServiceAccount.Trim()) {
                        Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): läuft bereits unter '$($Config.ServiceAccount)' – übersprungen."
                        continue
                    }
                }
                try {
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Konto wird von '$(if ($script:nodeServiceAccounts[$nc.Hostname]) { $script:nodeServiceAccounts[$nc.Hostname] } else { $script:originalServiceAccount })' auf '$($Config.ServiceAccount)' geändert ..."
                    $svcName = if ($nc.SqlInstance -match '\\') {
                        'MSSQL$' + ($nc.SqlInstance -split '\\')[1]
                    } else { 'MSSQLSERVER' }
                    $wmiSvc = Get-WmiObject -ComputerName $nc.Hostname -Class Win32_Service `
                              -Filter "Name='$svcName'" -ErrorAction Stop
                    $ret = $wmiSvc.Change($null,$null,$null,$null,$null,$null,
                                          $Config.ServiceAccount,$Config.ServicePassword)
                    if ($ret.ReturnValue -eq 0) {
                        $wmiSvc.StopService() | Out-Null
                        Start-Sleep -Seconds 3
                        $wmiSvc.StartService() | Out-Null
                        Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Service-Konto erfolgreich aktualisiert."
                    } else {
                        Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): WMI Change() ReturnValue=$($ret.ReturnValue)"
                    }
                } catch {
                    Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Fehler beim Konto-Update – $_"
                }
            }
        }
    }

    # ------------------------------------------------------------------ #
    # 2. AlwaysOn / HADR aktivieren                                       #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg 'Schritt 2: HADR auf allen Nodes aktivieren'
    foreach ($nc in $activeNodes) {
        try {
            # HADR-Status: 'hadr enabled' gibt es in sys.configurations nicht (früher lief
            # deshalb bei jedem Lauf ein unnötiger Dienst-Neustart), maßgeblich ist SERVERPROPERTY.
            $hadrEnabled = (Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -EnableException `
                -Query "SELECT CAST(SERVERPROPERTY('IsHadrEnabled') AS int) AS v").v -eq 1

            if (-not $hadrEnabled) {
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): HADR wird aktiviert ..."
                Enable-SqlHadr -Node $nc -SqlCred $sqlCred -Rtb $Rtb
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): HADR aktiviert – SQL Server bereit."
            } else {
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): HADR bereits aktiv – übersprungen."
            }
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): HADR-Aktivierung fehlgeschlagen – $_"
        }
    }

    # ------------------------------------------------------------------ #
    # 3. Mirroring-Endpoint anlegen                                       #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg "Schritt 3: Endpoint 'HADR_Endpoint' (Port $($Config.EndpointPort)) konfigurieren"
    foreach ($nc in $activeNodes) {
        try {
            # Endpoint per T-SQL prüfen
            $epCheck = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                -Query "SELECT name FROM sys.endpoints WHERE type = 4" `
                -ErrorAction SilentlyContinue | Select-Object -First 1

            if (-not $epCheck) {
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Endpoint wird erstellt ..."
                # AUTHORIZATION setzt explizit den Endpoint-Eigentümer.
                # Ohne Klausel wäre es der aktuell ausführende Login –
                # beim SQL-Auth-Fallback der temporäre AGSetup_*-Login,
                # der am Ende gelöscht wird (verwaister Eigentümer).
                # Wir verwenden das Service-Konto wenn bekannt, sonst suchen wir einen gültigen sysadmin
                # (handhabe: 'sa' könnte umbenannt oder deaktiviert sein)
                $epOwner = Get-ValidSysAdminLogin -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -PreferredLogin $Config.ServiceAccount
                Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -EnableException -Query @"
CREATE ENDPOINT [HADR_Endpoint]
    AUTHORIZATION [$epOwner]
    STATE = STARTED
    AS TCP (LISTENER_PORT = $($Config.EndpointPort))
    FOR DATABASE_MIRRORING (ROLE = ALL, ENCRYPTION = REQUIRED ALGORITHM AES);
"@
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Endpoint erstellt und gestartet."
            } else {
                # Sicherstellen dass Endpoint gestartet ist
                Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -ErrorAction SilentlyContinue `
                    -Query "ALTER ENDPOINT [HADR_Endpoint] STATE = STARTED;"
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Endpoint bereits vorhanden – übersprungen."
            }
        } catch {
            Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Endpoint-Fehler – $_"
        }
    }

    # ------------------------------------------------------------------ #
    # 4. Endpoint-Berechtigungen für Service-Konto                        #
    # ------------------------------------------------------------------ #
    if ($Config.ServiceAccount) {
        Write-RtfSection -Rtb $Rtb -Msg 'Schritt 4: Endpoint CONNECT-Berechtigung setzen'

        # Im SQL-Login-Pfad ist die PBM-Policy bereits bis zum Cleanup deaktiviert.
        # Im Windows-Pfad nur für diesen Schritt (CREATE LOGIN würde per Trigger zurückgerollt).
        if (-not $sqlCred) { Set-PbmPolicy -Enable $false -Nodes $activeNodes -SqlCred $null -Rtb $Rtb }

        foreach ($nc in $activeNodes) {
            try {
                # Login prüfen – beide Formate (DOMAIN\User und UPN) abdecken
                $loginCheckSql = "SELECT name FROM sys.server_principals WHERE name IN (N'$($Config.ServiceAccount)'"
                if ($script:serviceAccountUpn) { $loginCheckSql += ", N'$($script:serviceAccountUpn)'" }
                $loginCheckSql += ')'
                $loginCheck = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Query $loginCheckSql -ErrorAction SilentlyContinue | Select-Object -First 1

                # Tatsächlich verwendeter Login-Name (fuer GRANT CONNECT)
                $actualLoginName = if ($loginCheck) { $loginCheck.name } else { $Config.ServiceAccount }

                if (-not $loginCheck) {
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Login '$($Config.ServiceAccount)' wird angelegt ..."
                    $loginCreated = $false

                    # Versuch 1: DOMAIN\User Format
                    try {
                        Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                            -Query "CREATE LOGIN [$($Config.ServiceAccount)] FROM WINDOWS" `
                            -EnableException:$true
                        $actualLoginName = $Config.ServiceAccount
                        $loginCreated    = $true
                        Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Login angelegt (DOMAIN\User)."
                    } catch {
                        $loginErr = $_.Exception.Message -replace '\r?\n',' '
                        if ($loginErr -match 'trigger') {
                            # Kein AD-Problem: ein Server-Trigger (meist PBM 'On Change: Prevent') hat zurückgerollt
                            $trg = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -ErrorAction SilentlyContinue `
                                -Query "SELECT name FROM sys.server_triggers WHERE is_disabled = 0"
                            $pol = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -ErrorAction SilentlyContinue `
                                -Query "SELECT name FROM msdb.dbo.syspolicy_policies WHERE is_enabled = 1 AND execution_mode = 1"
                            Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): CREATE LOGIN durch Server-Trigger zurückgerollt ('$loginErr')"
                            $trgNames = if ($trg) { (@($trg) | ForEach-Object { $_.name }) -join ', ' } else { '(keine)' }
                            $polNames = if ($pol) { (@($pol) | ForEach-Object { $_.name }) -join ', ' } else { '(keine)' }
                            Write-RtfWarn -Rtb $Rtb -Msg "    Aktive Server-Trigger: $trgNames"
                            Write-RtfWarn -Rtb $Rtb -Msg "    Aktive PBM-Policies (On Change: Prevent): $polNames"
                        } else {
                            Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): DOMAIN\User nicht auflösbar ('$loginErr')"
                        }
                    }

                    # Versuch 2: UPN-Format (Cross-Domain-Fallback)
                    if (-not $loginCreated -and $script:serviceAccountUpn) {
                        Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): Versuche UPN-Format '$($script:serviceAccountUpn)' ..."
                        try {
                            Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                                -Query "CREATE LOGIN [$($script:serviceAccountUpn)] FROM WINDOWS" `
                                -EnableException:$true
                            $actualLoginName = $script:serviceAccountUpn
                            $loginCreated    = $true
                            Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Login angelegt (UPN-Format)."
                        } catch {
                            Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): UPN-Format ebenfalls nicht auflösbar – Cross-Domain AD-Lookup schlägt fehl."
                        }
                    }

                    # Versuch 3: Zertifikat-basierte Endpoint-Authentifizierung einrichten.
                    # Gilt für ALLE Nodes – danach ist Schritt 4 abgeschlossen.
                    if (-not $loginCreated) {
                        Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): Windows-Login nicht anlegbar. Endpoint wird auf Zertifikat-Authentifizierung umgestellt ..."
                        try {
                            _Set-HadrEndpointCertAuth -ActiveNodes $activeNodes -SqlCred $sqlCred -Rtb $Rtb -PrimaryInstance $primaryInstance
                        } catch {
                            Write-RtfError -Rtb $Rtb -Msg "  Zertifikat-Setup fehlgeschlagen – $_"
                            Write-RtfError -Rtb $Rtb -Msg "  MANUELL ERFORDERLICH: Endpoint-Authentifizierung (Windows-Login + GRANT CONNECT oder Zertifikate) einrichten"
                        }
                        break
                    }
                } else {
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): Login '$actualLoginName' bereits vorhanden – übersprungen."
                }

                # Endpoint per T-SQL prüfen, dann CONNECT grantieren
                $epExists = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Query "SELECT name FROM sys.endpoints WHERE type = 4" `
                    -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($epExists) {
                    try {
                        Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                            -Query "GRANT CONNECT ON ENDPOINT::[HADR_Endpoint] TO [$actualLoginName]" `
                            -EnableException:$true
                        Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): CONNECT-Berechtigung gesetzt für '$actualLoginName'."
                    } catch {
                        Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): GRANT CONNECT fehlgeschlagen – $_"
                    }
                }
            } catch {
                Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Fehler in Schritt 4 – $_"
            }
        }

        if (-not $sqlCred) { Set-PbmPolicy -Enable $true -Nodes $activeNodes -SqlCred $null -Rtb $Rtb }
    }

    # ------------------------------------------------------------------ #
    # 5. Test-Datenbank auf Primary anlegen                               #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg "Schritt 5: Testdatenbank '$($Config.TestDatabase)' erstellen"

    # Reste eines fehlgeschlagenen Versuchs: Testdatenbank, die zu keiner AG (mehr) gehört
    # und nicht ONLINE ist (typisch: Secondary im RESTORING), blockiert Autoseeding bzw.
    # Neuanlage und wird entfernt. ONLINE-Datenbanken außerhalb einer AG werden auf
    # Secondaries nur gemeldet, nie gelöscht.
    foreach ($nc in $activeNodes) {
        try {
            $leftover = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -EnableException `
                -Query "SELECT state_desc AS state, CASE WHEN group_database_id IS NULL THEN 0 ELSE 1 END AS in_ag FROM sys.databases WHERE name = N'$($Config.TestDatabase)'"
            if (-not $leftover) { continue }
            if ($leftover.in_ag -eq 1) {
                Write-RtfInfo -Rtb $Rtb -Msg "  $($nc.SqlInstance): '$($Config.TestDatabase)' gehört zu einer AG ($($leftover.state)) – unverändert."
            } elseif ($leftover.state -ne 'ONLINE') {
                Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): '$($Config.TestDatabase)' steht auf $($leftover.state) ohne AG (Rest eines fehlgeschlagenen Versuchs) – wird entfernt ..."
                Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -EnableException `
                    -Query "DROP DATABASE [$($Config.TestDatabase)];"
                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): '$($Config.TestDatabase)' entfernt."
            } elseif ($nc.SqlInstance -ne $primaryInstance) {
                Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): '$($Config.TestDatabase)' ist ONLINE, aber in keiner AG – blockiert das Autoseeding. Bitte prüfen und ggf. manuell löschen."
            }
        } catch {
            Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): Prüfung/Entfernen von '$($Config.TestDatabase)' fehlgeschlagen – $_"
        }
    }

    try {
        $dbCheck = Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred `
            -Query "SELECT name FROM sys.databases WHERE name = N'$($Config.TestDatabase)'" `
            -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $dbCheck) {
            Write-RtfInfo -Rtb $Rtb -Msg "  Datenbank wird angelegt ..."
            Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred -EnableException `
                -Query "CREATE DATABASE [$($Config.TestDatabase)];"
            Write-RtfSuccess -Rtb $Rtb -Msg "  Datenbank '$($Config.TestDatabase)' erstellt."
        } else {
            Write-RtfInfo -Rtb $Rtb -Msg "  Datenbank '$($Config.TestDatabase)' bereits vorhanden."
        }

        # Recovery-Modell auf FULL setzen
        Write-RtfInfo -Rtb $Rtb -Msg "  Recovery-Modell wird auf FULL gesetzt ..."
        Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred -EnableException `
            -Query "ALTER DATABASE [$($Config.TestDatabase)] SET RECOVERY FULL;"
        Write-RtfSuccess -Rtb $Rtb -Msg "  Recovery-Modell: FULL"

        # Initial-Backup per T-SQL
        Write-RtfInfo -Rtb $Rtb -Msg "  Initiales Full-Backup wird erstellt ..."
        $backupFile = "$($Config.BackupShare)\$($Config.TestDatabase)_init.bak"
        Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred -EnableException `
            -Query "BACKUP DATABASE [$($Config.TestDatabase)] TO DISK = N'$backupFile' WITH INIT, STATS = 10;"
        Write-RtfSuccess -Rtb $Rtb -Msg "  Backup erfolgreich: $backupFile"
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "  Datenbankvorb. fehlgeschlagen – $_"
    }

    # ------------------------------------------------------------------ #
    # 6. Availability Group anlegen                                       #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg "Schritt 6: Availability Group '$($Config.AGName)' erstellen"
    # Vorbereitetes AD-Objekt des Listeners prüfen (nur lesen); der Listener nutzt es später.
    $null = Test-ListenerAdObject -Name $Config.ListenerName -Rtb $Rtb
    try {
        $agCheck = Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred `
            -Query "SELECT name FROM sys.availability_groups WHERE name = N'$($Config.AGName)'" `
            -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($agCheck) {
            Write-RtfWarn -Rtb $Rtb -Msg "  AG '$($Config.AGName)' bereits vorhanden – Schritt übersprungen."
        } else {
            Write-RtfInfo -Rtb $Rtb -Msg "  AG wird per T-SQL angelegt ..."

            $failMode  = if ($Config.FailoverMode -eq 'Automatic') { 'AUTOMATIC' } else { 'MANUAL' }
            $availMode = if ($Config.FailoverMode -eq 'Automatic') { 'SYNCHRONOUS_COMMIT' } else { 'ASYNCHRONOUS_COMMIT' }
            $agName    = $Config.AGName
            $dbName    = $Config.TestDatabase
            $epPort    = $Config.EndpointPort

            $backupPref = switch ($Config.BackupPreference) {
                'Secondary'        { 'SECONDARY_ONLY' }
                'PreferSecondary'  { 'SECONDARY' }
                'None'             { 'NONE' }
                default            { 'PRIMARY' }
            }

            # WSFC-Gruppe prüfen und bereinigen
            # Wenn eine WSFC-Gruppe mit dem AG-Namen existiert aber keine SQL-AG dazu,
            # ist das ein Überrest eines fehlgeschlagenen Versuchs.
            # Lösung: WSFC-Gruppe löschen + Registry-Key HadrAgNameToldMap bereinigen,
            # dann CREATE AVAILABILITY GROUP neu anlegen.
            $wsfcGroup = Get-ClusterGroup -Name $agName -ErrorAction SilentlyContinue
            if ($wsfcGroup) {
                # Nur ein Rest eines fehlgeschlagenen CREATE AVAILABILITY GROUP enthält eine
                # AG-Ressource. Eine Rolle ohne AG-Ressource (z.B. ein vorbereiteter Client Access
                # Point) gehört jemand anderem und wird nie gelöscht.
                $groupHasAg = @(Get-ClusterResource -ErrorAction SilentlyContinue | Where-Object {
                    (Get-ClusterObjectName $_.OwnerGroup) -eq $agName -and
                    (Get-ClusterObjectName $_.ResourceType) -eq 'SQL Server Availability Group' }).Count -gt 0
                if (-not $groupHasAg) {
                    throw "Im Cluster gibt es schon eine Rolle '$agName' ohne Availability Group. Sie gehört nicht zu diesem Setup und wird nicht gelöscht: anderen AG-Namen eintragen."
                }
                Write-RtfWarn -Rtb $Rtb -Msg "  Verwaiste WSFC-Gruppe '$agName' gefunden."

                # Enthält sie Netzwerknamen, deaktiviert der Cluster beim Löschen deren
                # AD-Computerobjekte (ein Listener mit dem Namen scheitert dann mit 0x533).
                # Das nie ohne ausdrückliche Zustimmung: ohne Ja wird nichts gelöscht.
                $vcoNames = @(Get-ListenerNetworkName -GroupName $agName)
                if ($vcoNames.Count -gt 0 -and -not (Confirm-NetworkNameRemoval -Names $vcoNames -What "die verwaiste WSFC-Rolle '$agName'")) {
                    throw "WSFC-Rolle '$agName' NICHT gelöscht (enthält Netzwerkname(n) $($vcoNames -join ', ')). Ohne Löschen ist keine AG mit diesem Namen möglich: die Rolle nach Rücksprache mit dem AD-Team löschen (Tool erneut starten und mit 'Ja' bestätigen)."
                }

                # 1. WSFC-Gruppe offline nehmen und löschen
                try {
                    $wsfcGroup | Stop-ClusterGroup -ErrorAction SilentlyContinue | Out-Null
                    Start-Sleep -Seconds 2
                    Remove-ClusterGroup -Name $agName -RemoveResources -Force -ErrorAction Stop
                    Write-RtfSuccess -Rtb $Rtb -Msg "  WSFC-Gruppe '$agName' gelöscht."
                    # Nur das AD-Team anfordern, wenn das Objekt wirklich deaktiviert wurde.
                    # Bleibt es aktiv (oder ist es nicht prüfbar), legt das Tool AG und Listener
                    # im selben Lauf an; ein Fehler zeigt sich dort mit Hinweis (0x533).
                    foreach ($vn in $vcoNames) {
                        if ((Test-ListenerAdObject -Name $vn -Rtb $Rtb) -eq 'disabled') {
                            Write-VcoDisabledHint -Names @($vn) -Rtb $Rtb
                        }
                    }
                } catch {
                    Write-RtfWarn -Rtb $Rtb -Msg "  WSFC-Gruppe konnte nicht gelöscht werden: $_"
                }

                # 2. Registry-Key HadrAgNameToldMap auf allen Nodes bereinigen
                # Dieser Key mappt AG-Namen auf WSFC-Gruppen-IDs und verhindert Neuanlage
                # Erst über die Remote-Registry (kein WinRM), PSRemoting nur als Fallback.
                foreach ($nc in $activeNodes) {
                    try {
                        $hive = [Microsoft.Win32.RegistryKey]::OpenRemoteBaseKey('LocalMachine', $nc.Hostname)
                        try {
                            $key = $hive.OpenSubKey('Cluster\HadrAgNameToldMap', $true)
                            if ($key) {
                                if ($key.GetValueNames() -contains $agName) { $key.DeleteValue($agName) }
                                $key.Close()
                            }
                        } finally { $hive.Close() }
                        Write-RtfSuccess -Rtb $Rtb -Msg "  Registry HadrAgNameToldMap auf '$($nc.Hostname)' bereinigt."
                    } catch {
                        $regErr = $_.Exception.Message
                        try {
                            Invoke-Command -ComputerName $nc.Hostname -ErrorAction Stop -ScriptBlock {
                                $regPath = 'HKLM:\Cluster\HadrAgNameToldMap'
                                if (Test-Path $regPath) {
                                    $props = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
                                    $props.PSObject.Properties |
                                        Where-Object { $_.Name -notlike 'PS*' -and $_.Name -eq $using:agName } |
                                        ForEach-Object {
                                            Remove-ItemProperty -Path $regPath -Name $_.Name -ErrorAction SilentlyContinue
                                        }
                                }
                            }
                            Write-RtfSuccess -Rtb $Rtb -Msg "  Registry HadrAgNameToldMap auf '$($nc.Hostname)' bereinigt (via PSRemoting)."
                        } catch {
                            Write-RtfWarn -Rtb $Rtb -Msg "  Registry auf '$($nc.Hostname)' nicht bereinigt: Remote-Registry: $regErr | PSRemoting: $_"
                        }
                    }
                }
                Start-Sleep -Seconds 3
            }

            # Replica-Definitionen – alle in einer REPLICA ON Klausel, kommagetrennt
            $replicaDefs = @()
            foreach ($nc in $activeNodes) {
                $fqhn = if ($nc.Hostname) { $nc.Hostname } else { ($nc.SqlInstance -split '\\')[0] }
                $replicaDefs += "N'$($nc.SqlInstance)' WITH (ENDPOINT_URL = N'TCP://$($fqhn):$($epPort)', FAILOVER_MODE = $failMode, AVAILABILITY_MODE = $availMode, SEEDING_MODE = AUTOMATIC, SECONDARY_ROLE (ALLOW_CONNECTIONS = ALL))"
            }
            $replicaClause = $replicaDefs -join ",`r`n    "

            # CLUSTER_TYPE = WSFC immer angeben – WSFC-Gruppe wurde ggf. oben bereinigt
            $createAgSql = @"
CREATE AVAILABILITY GROUP [$agName]
WITH (
    AUTOMATED_BACKUP_PREFERENCE = $backupPref,
    DB_FAILOVER = OFF,
    DTC_SUPPORT = NONE,
    CLUSTER_TYPE = WSFC,
    REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 0
)
FOR DATABASE [$dbName]
REPLICA ON
    $replicaClause;
"@

            # Leere Zeilen bereinigen
            $createAgSql = ($createAgSql -split "`r?`n" | Where-Object { $_.Trim() -ne '' }) -join "`r`n"

            # AG-Anlage per sqlcmd – garantiert frische Verbindung nach Dienst-Neustart.
            $sqlFile = [System.IO.Path]::GetTempFileName() -replace '\.tmp$', '.sql'
            $createAgSql | Set-Content -Path $sqlFile -Encoding UTF8

            try {
                if ($sqlCred) {
                    $sqlOut = & sqlcmd -S $primaryInstance -U $sqlCred.UserName `
                        -P $sqlCred.GetNetworkCredential().Password `
                        -i $sqlFile -b 2>&1
                } else {
                    $sqlOut = & sqlcmd -S $primaryInstance -E -i $sqlFile -b 2>&1
                }
                if ($LASTEXITCODE -ne 0) {
                    throw "sqlcmd ExitCode $LASTEXITCODE`: $($sqlOut -join ' ')"
                }
                Write-RtfSuccess -Rtb $Rtb -Msg "  AG '$agName' auf Primary angelegt."
            } finally {
                Remove-Item $sqlFile -ErrorAction SilentlyContinue
            }

            # Secondaries der AG beitreten lassen und Autoseed genehmigen
            foreach ($sec in $secondaries) {
                try {
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($sec.SqlInstance): AG beitreten ..."
                    $joinSql = "ALTER AVAILABILITY GROUP [$agName] JOIN; ALTER AVAILABILITY GROUP [$agName] GRANT CREATE ANY DATABASE;"
                    if ($sqlCred) {
                        $joinOut = & sqlcmd -S $sec.SqlInstance -U $sqlCred.UserName `
                            -P $sqlCred.GetNetworkCredential().Password `
                            -Q $joinSql -b 2>&1
                    } else {
                        $joinOut = & sqlcmd -S $sec.SqlInstance -E -Q $joinSql -b 2>&1
                    }
                    if ($LASTEXITCODE -ne 0) {
                        throw "sqlcmd ExitCode $LASTEXITCODE`: $($joinOut -join ' ')"
                    }
                    Write-RtfSuccess -Rtb $Rtb -Msg "  $($sec.SqlInstance): Beigetreten, Autoseed genehmigt."
                } catch {
                    Write-RtfError -Rtb $Rtb -Msg "  $($sec.SqlInstance): Beitritt fehlgeschlagen – $_"
                }
            }

            # Failover-Modus auf Secondary explizit setzen (vom Primary aus).
            # CREATE AVAILABILITY GROUP setzt den Modus in der Definition, aber
            # beim JOIN kann SQL Server den Modus zuruecksetzen (besonders bei
            # Zertifikat-Auth oder verzoegerter Endpoint-Verbindung).
            # MODIFY REPLICA stellt sicher dass Primary UND Secondary denselben
            # konfigurierten Modus haben.
            foreach ($sec in $secondaries) {
                try {
                    # MODIFY REPLICA erlaubt nur EINE Option pro Statement. Reihenfolge:
                    # AUTOMATIC braucht vorher SYNCHRONOUS_COMMIT, ASYNCHRONOUS_COMMIT
                    # braucht vorher MANUAL.
                    $setAvail = "ALTER AVAILABILITY GROUP [$agName] MODIFY REPLICA ON N'$($sec.SqlInstance)' WITH (AVAILABILITY_MODE = $availMode);"
                    $setFail  = "ALTER AVAILABILITY GROUP [$agName] MODIFY REPLICA ON N'$($sec.SqlInstance)' WITH (FAILOVER_MODE = $failMode);"
                    $modifyReplicaSql = if ($failMode -eq 'AUTOMATIC') { "$setAvail $setFail" } else { "$setFail $setAvail" }
                    Write-RtfInfo -Rtb $Rtb -Msg "  $($sec.SqlInstance): Failover-Modus auf '$failMode' setzen ..."
                    if ($sqlCred) {
                        $modOut = & sqlcmd -S $primaryInstance -U $sqlCred.UserName `
                            -P $sqlCred.GetNetworkCredential().Password `
                            -Q $modifyReplicaSql -b 2>&1
                    } else {
                        $modOut = & sqlcmd -S $primaryInstance -E -Q $modifyReplicaSql -b 2>&1
                    }
                    if ($LASTEXITCODE -ne 0) {
                        Write-RtfWarn -Rtb $Rtb -Msg "  $($sec.SqlInstance): MODIFY REPLICA fehlgeschlagen (nicht kritisch) – $($modOut -join ' ')"
                    } else {
                        Write-RtfSuccess -Rtb $Rtb -Msg "  $($sec.SqlInstance): Failover-Modus '$failMode' gesetzt."
                    }
                } catch {
                    Write-RtfWarn -Rtb $Rtb -Msg "  $($sec.SqlInstance): MODIFY REPLICA Fehler (nicht kritisch) – $_"
                }
            }

            # AG-Eigentümer auf jedem Replikat auf das SQL-Dienstkonto setzen. Wer CREATE bzw. JOIN
            # ausführt, wird Eigentümer: beim SQL-Auth-Fallback das temporäre AGSetup_*-Login, das
            # im Cleanup gelöscht wird (verwaister Eigentümer). Dienstkonto bevorzugt, sonst sysadmin.
            foreach ($ownNode in @($primaryInstance) + @($secondaries | ForEach-Object { $_.SqlInstance })) {
                try {
                    $agOwner = $null
                    if ($Config.ServiceAccount) {
                        $svcHit = Invoke-DbaQuery -SqlInstance $ownNode -SqlCredential $sqlCred -EnableException `
                            -Query "SELECT name FROM sys.server_principals WHERE name = N'$($Config.ServiceAccount -replace "'", "''")'"
                        if ($svcHit) { $agOwner = $svcHit.name }
                    }
                    if (-not $agOwner) {
                        $agOwner = Get-ValidSysAdminLogin -SqlInstance $ownNode -SqlCredential $sqlCred -PreferredLogin $Config.ServiceAccount
                    }
                    Invoke-DbaQuery -SqlInstance $ownNode -SqlCredential $sqlCred -EnableException `
                        -Query "ALTER AUTHORIZATION ON AVAILABILITY GROUP::[$agName] TO [$($agOwner -replace '\]', ']]')];"
                    Write-RtfInfo -Rtb $Rtb -Msg "  ${ownNode}: AG-Eigentümer = $agOwner."
                } catch {
                    Write-RtfWarn -Rtb $Rtb -Msg "  ${ownNode}: AG-Eigentümer konnte nicht gesetzt werden (nicht kritisch) – $_"
                    Write-RtfWarn -Rtb $Rtb -Msg "  Bitte manuell: ALTER AUTHORIZATION ON AVAILABILITY GROUP::[$agName] TO [<Dienstkonto>];"
                }
            }

            Write-RtfSuccess -Rtb $Rtb -Msg "  AG '$agName' erfolgreich erstellt."
        }
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "  AG-Erstellung fehlgeschlagen – $_"
    }


    # ------------------------------------------------------------------ #
    # 7. Listener konfigurieren                                           #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg "Schritt 7: AG-Listener '$($Config.ListenerName)' konfigurieren"
    try {
        # Frische sqlcmd-Verbindung – umgeht dbaTools Connection-Cache nach Dienst-Neustart
        $agCheckSql = "SET NOCOUNT ON; SELECT COUNT(*) AS n FROM sys.availability_groups WHERE name = N'$($Config.AGName)';"
        $agCount = '0'
        for ($attempt = 1; $attempt -le 6; $attempt++) {
            if ($sqlCred) {
                $agOut = & sqlcmd -S $primaryInstance -U $sqlCred.UserName `
                    -P $sqlCred.GetNetworkCredential().Password `
                    -Q $agCheckSql -h -1 -b 2>&1
            } else {
                $agOut = & sqlcmd -S $primaryInstance -E -Q $agCheckSql -h -1 -b 2>&1
            }
            $agCount = ($agOut | Where-Object { $_ -match '^\s*\d+\s*$' } | Select-Object -First 1) -replace '\s',''
            if ($agCount -eq '1') { break }
            Write-RtfInfo -Rtb $Rtb -Msg "  AG noch nicht sichtbar – warte 10s (Versuch $attempt/6) ..."
            Start-Sleep -Seconds 10
        }

        if ($agCount -eq '1') {
            $lsnSql = "SET NOCOUNT ON; SELECT COUNT(*) AS n FROM sys.availability_group_listeners l JOIN sys.availability_groups ag ON ag.group_id = l.group_id WHERE ag.name = N'$($Config.AGName)';"
            if ($sqlCred) {
                $lsnOut = & sqlcmd -S $primaryInstance -U $sqlCred.UserName `
                    -P $sqlCred.GetNetworkCredential().Password `
                    -Q $lsnSql -h -1 -b 2>&1
            } else {
                $lsnOut = & sqlcmd -S $primaryInstance -E -Q $lsnSql -h -1 -b 2>&1
            }
            $lsnCount = ($lsnOut | Where-Object { $_ -match '^\s*\d+\s*$' } | Select-Object -First 1) -replace '\s',''

            if ($lsnCount -ne '1') {
                $subnetMask = if ($Config.ListenerSubnetMask) { $Config.ListenerSubnetMask } else { '255.255.255.0' }
                $lsnCreateSql = "ALTER AVAILABILITY GROUP [$($Config.AGName)] ADD LISTENER N'$($Config.ListenerName)' (WITH IP ((N'$($Config.ListenerIP)', N'$subnetMask')), PORT = $($Config.ListenerPort));"
                # SQL kennt keinen Listener, der Cluster hat aber noch Netzwerkname/IP in der
                # AG-Rolle: Rest eines fehlgeschlagenen Versuchs (sonst Msg 41057 "already exists").
                # Das Entfernen deaktiviert das AD-Computerobjekt (nur nach Rückfrage); ein Neuanlegen
                # im selben Lauf scheitert daher sicher (0x533) und hinterlässt den nächsten Rest.
                $orphanNames = @(Get-ListenerNetworkName -GroupName $Config.AGName)
                $orphan = Remove-OrphanListenerResource -GroupName $Config.AGName -Rtb $Rtb
                if ($orphan -eq 'removed') {
                    Write-VcoDisabledHint -Names (@($orphanNames) + $Config.ListenerName) -Rtb $Rtb
                    Write-RtfWarn -Rtb $Rtb -Msg "  Listener wird in diesem Lauf NICHT angelegt. Nach der AD-Freigabe das Tool erneut starten oder auf '$primaryInstance' ausführen:"
                    Write-RtfWarn -Rtb $Rtb -Msg "    $lsnCreateSql"
                } elseif ($orphan -eq 'kept') {
                    Write-RtfWarn -Rtb $Rtb -Msg "  Listener wird NICHT angelegt: verwaiste Listener-Ressourcen in der Rolle '$($Config.AGName)' blockieren ihn (Msg 41057)."
                    Write-RtfWarn -Rtb $Rtb -Msg "  Ablauf: Ressourcen entfernen, AD-Team aktiviert '$($Config.ListenerName)', dann auf '$primaryInstance': $lsnCreateSql"
                } elseif ($Config.ListenerIP -and $Config.ListenerPort) {
                    Write-RtfInfo -Rtb $Rtb -Msg "  Listener wird angelegt ..."
                    if ($sqlCred) {
                        $lsnCreate = & sqlcmd -S $primaryInstance -U $sqlCred.UserName `
                            -P $sqlCred.GetNetworkCredential().Password `
                            -Q $lsnCreateSql -b 2>&1
                    } else {
                        $lsnCreate = & sqlcmd -S $primaryInstance -E -Q $lsnCreateSql -b 2>&1
                    }
                    if ($LASTEXITCODE -eq 0) {
                        Write-RtfSuccess -Rtb $Rtb -Msg "  Listener '$($Config.ListenerName)' ($($Config.ListenerIP):$($Config.ListenerPort)) erstellt."
                    } else {
                        Write-RtfError -Rtb $Rtb -Msg "  Listener-Anlage fehlgeschlagen: $($lsnCreate -join ' ')"
                        Write-RtfWarn  -Rtb $Rtb -Msg "  Mögliche Ursachen: AD-Computerobjekt '$($Config.ListenerName)' deaktiviert (Cluster-Fehler 0x533, z. B. nach dem Löschen einer früheren Listener-Ressource) oder dem Cluster-Konto fehlen Rechte in der OU. Den genauen Code zeigt das Ereignisprotokoll 'FailoverClustering' zur Ressource '$($Config.AGName)_$($Config.ListenerName)'."
                        # Rest des Fehlversuchs sofort entfernen, damit der nächste Versuch nicht an 41057 scheitert
                        if ((Remove-OrphanListenerResource -GroupName $Config.AGName -Rtb $Rtb) -eq 'removed') {
                            Write-VcoDisabledHint -Names @($Config.ListenerName) -Rtb $Rtb
                        }
                        Write-RtfWarn  -Rtb $Rtb -Msg "  Nach der AD-Freigabe das Tool erneut starten oder auf '$primaryInstance' ausführen: $lsnCreateSql"
                    }
                } else {
                    Write-RtfWarn -Rtb $Rtb -Msg "  Listener-IP oder -Port fehlen – übersprungen."
                }
            } else {
                Write-RtfInfo -Rtb $Rtb -Msg "  Listener bereits vorhanden – übersprungen."
            }
        } else {
            Write-RtfWarn -Rtb $Rtb -Msg "  AG nach 60s noch nicht sichtbar – Listener-Schritt übersprungen."
        }
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "  Listener-Konfiguration fehlgeschlagen – $_"
    }


    # ------------------------------------------------------------------ #
    # 8. AG-Sync Job auf allen Nodes anlegen                             #
    #    Synchronisiert Logins, Agent-Jobs und Linked Server vom Primary  #
    #    zum Secondary. Laeuft auf beiden Nodes, prueft selbst ob Primary. #
    #    Named Instance sicher: Instanzname beim Anlegen eingebettet.    #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg 'Schritt 8: AG-Sync Job anlegen'
    try {
        # Job-Name: INI-Wert wenn gesetzt, sonst Standardname
        $jobNameDefault = 'AG Sync - Logins, Jobs, LinkedServer'
        $jobName = if ($script:iniConfig['AG_SYNC_JOB_NAME']) {
            $script:iniConfig['AG_SYNC_JOB_NAME']
        } else {
            $jobNameDefault
        }
        Write-RtfInfo -Rtb $Rtb -Msg "  Job-Name: '$jobName'$(if ($script:iniConfig['AG_SYNC_JOB_NAME']) {' (aus INI)'} else {' (Standardname)'})"
        $jobCategory = 'Database Maintenance'
        $jobDesc     = 'Synchronisiert Logins, Agent-Jobs und Linked Server vom Primary zum Secondary. Wird auf allen AG-Nodes ausgefuehrt, laeuft aber nur auf dem aktuellen Primary.'
        $jobSchedule = 'AG Sync täglich 02:00'

        foreach ($nc in $activeNodes) {
            try {
                # Gegenknoten ermitteln (alle anderen Nodes)
                $otherInstances = ($activeNodes |
                    Where-Object { $_.SqlInstance -ne $nc.SqlInstance } |
                    ForEach-Object { $_.SqlInstance }) -join "','"

                # Instanznamen fest einbetten – Named Instance sicher
                $thisInst  = $nc.SqlInstance
                $jobScript = @"
Import-Module dbatools -ErrorAction Stop

# Instanznamen beim Job-Anlegen eingebettet (Named Instance sicher)
`$thisInstance   = '$thisInst'
`$otherInstances = @('$otherInstances')

# Nur auf dem aktuellen Primary ausfuehren
try {
    `$primary = (Invoke-DbaQuery -SqlInstance `$thisInstance ``
        -Query 'SELECT primary_replica FROM sys.dm_hadr_availability_group_states' ``
        -ErrorAction Stop).primary_replica
} catch {
    Write-Output "Fehler bei Primary-Ermittlung: `$_"; exit 1
}

if (`$thisInstance -ne `$primary) {
    Write-Output "Dieser Node (`$thisInstance) ist nicht Primary (`$primary) - kein Sync noetig."; exit 0
}

# Sync zu allen Secondary-Nodes
foreach (`$dest in `$otherInstances) {
    Write-Output "Sync von `$thisInstance nach `$dest ..."
    try {
        Copy-DbaLogin        -Source `$thisInstance -Destination `$dest ``
                             -SyncSysDbPermissions -ExcludeSystemLogin -EnableException
        Write-Output "  Logins: OK"
    } catch { Write-Output "  Logins: FEHLER - `$_" }
    try {
        Copy-DbaAgentJob     -Source `$thisInstance -Destination `$dest ``
                             -ExcludeJob 'AG Sync*' -EnableException
        Write-Output "  Agent-Jobs: OK"
    } catch { Write-Output "  Agent-Jobs: FEHLER - `$_" }
    try {
        Copy-DbaLinkedServer -Source `$thisInstance -Destination `$dest ``
                             -EnableException
        Write-Output "  Linked Server: OK"
    } catch { Write-Output "  Linked Server: FEHLER - `$_" }
    Write-Output "Sync nach `$dest abgeschlossen."
}
"@

                # Job bereits vorhanden? Dann nur Hinweis, vorhandenen Job unverändert lassen.
                $jobExists = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Query "SELECT name FROM msdb.dbo.sysjobs WHERE name = N'$jobName'" `
                    -EnableException | Select-Object -First 1

                if ($jobExists) {
                    Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): Job '$jobName' bereits vorhanden – Anlage übersprungen, vorhandener Job bleibt unverändert."
                    continue
                }

                # Job anlegen
                # Verwende gültigen sysadmin als Owner (handhabe: 'sa' könnte umbenannt/deaktiviert sein)
                $jobOwner = Get-ValidSysAdminLogin -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -PreferredLogin $Config.ServiceAccount
                $job = New-DbaAgentJob -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Job $jobName -Description $jobDesc -Category $jobCategory `
                    -OwnerLogin $jobOwner -EnableException

                # Job-Step anlegen (PowerShell)
                New-DbaAgentJobStep -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Job $jobName -StepName 'AG Sync via dbatools' `
                    -Subsystem PowerShell -Command $jobScript `
                    -OnSuccessAction QuitWithSuccess -OnFailAction QuitWithFailure `
                    -EnableException | Out-Null

                # Zeitplan: täglich 02:00 Uhr
                $schedExists = Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Query "SELECT name FROM msdb.dbo.sysschedules WHERE name = N'$jobSchedule'" `
                    -ErrorAction SilentlyContinue | Select-Object -First 1
                if (-not $schedExists) {
                    New-DbaAgentSchedule -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                        -Job $jobName -Schedule $jobSchedule `
                        -FrequencyType Daily -FrequencyInterval 1 `
                        -StartDate (Get-Date -Format 'yyyyMMdd') -EndDate '99991231' `
                        -StartTime '020000' -EndTime '235959' -EnableException | Out-Null
                } else {
                    # Zeitplan existiert schon (z.B. von einem früheren Lauf), hängt aber nicht am
                    # neuen Job – Set-DbaAgentJobSchedule würde ihn nicht finden. Daher anhängen.
                    Invoke-DbaQuery -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred -EnableException `
                        -Query "DECLARE @id int = (SELECT TOP 1 schedule_id FROM msdb.dbo.sysschedules WHERE name = N'$jobSchedule' ORDER BY schedule_id); EXEC msdb.dbo.sp_attach_schedule @job_name = N'$jobName', @schedule_id = @id; EXEC msdb.dbo.sp_update_schedule @schedule_id = @id, @enabled = 1;"
                }

                # Job aktivieren
                Set-DbaAgentJob -SqlInstance $nc.SqlInstance -SqlCredential $sqlCred `
                    -Job $jobName -Enabled -EnableException | Out-Null

                Write-RtfSuccess -Rtb $Rtb -Msg "  $($nc.SqlInstance): Job '$jobName' angelegt (täglich 02:00)."

            } catch {
                if ("$_" -match 'already exists|bereits vorhanden') {
                    Write-RtfWarn -Rtb $Rtb -Msg "  $($nc.SqlInstance): Job '$jobName' bereits vorhanden – Anlage übersprungen."
                } else {
                    Write-RtfError -Rtb $Rtb -Msg "  $($nc.SqlInstance): Job-Anlage fehlgeschlagen – $_"
                }
            }
        }
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "  AG-Sync Job fehlgeschlagen – $_"
    }


    # ------------------------------------------------------------------ #
    # 9. Abschlussstatus per T-SQL                                        #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg 'Schritt 9: Konfiguration abgeschlossen – Status'

    # Autoseeding der Testdatenbank abwarten und Ergebnis je Secondary melden.
    # Fertig = Secondary SYNCHRONIZED/SYNCHRONIZING oder Seeding FAILED (mit Grund).
    Write-RtfInfo -Rtb $Rtb -Msg "  Warte auf Autoseeding von '$($Config.TestDatabase)' (max. 3 Minuten) ..."
    $seedSql = @"
SELECT ar.replica_server_name AS replica,
       drs.synchronization_state_desc AS sync_state,
       seed.current_state AS seed_state, seed.failure_state_desc AS seed_failure, seed.error_code AS seed_error
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
JOIN sys.dm_hadr_availability_replica_states ars ON ars.replica_id = ar.replica_id AND ars.is_local = 0
JOIN sys.availability_databases_cluster adc ON adc.group_id = ag.group_id AND adc.database_name = N'$($Config.TestDatabase)'
LEFT JOIN sys.dm_hadr_database_replica_states drs ON drs.replica_id = ar.replica_id AND drs.group_database_id = adc.group_database_id
OUTER APPLY (SELECT TOP 1 s.current_state, s.failure_state_desc, s.error_code
             FROM sys.dm_hadr_automatic_seeding s
             WHERE s.ag_id = ag.group_id AND s.ag_db_id = adc.group_database_id AND s.ag_remote_replica_id = ar.replica_id
             ORDER BY s.start_time DESC) seed
WHERE ag.name = N'$($Config.AGName)'
"@
    $seedRows = @()
    $deadline = (Get-Date).AddMinutes(3)
    do {
        Start-Sleep -Seconds 5
        try {
            $seedRows = @(Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred -EnableException -Query $seedSql)
        } catch { $seedRows = @() }
        $pending = @($seedRows | Where-Object {
            "$($_.sync_state)" -notin @('SYNCHRONIZED', 'SYNCHRONIZING') -and "$($_.seed_state)" -ne 'FAILED'
        })
    } while (($seedRows.Count -eq 0 -or $pending.Count -gt 0) -and (Get-Date) -lt $deadline)

    if ($seedRows.Count -eq 0) {
        Write-RtfWarn -Rtb $Rtb -Msg "  Seeding-Status nicht abfragbar – ist '$($Config.TestDatabase)' Teil der AG '$($Config.AGName)'?"
    }
    foreach ($r in $seedRows) {
        if ("$($r.sync_state)" -in @('SYNCHRONIZED', 'SYNCHRONIZING')) {
            Write-RtfSuccess -Rtb $Rtb -Msg "  $($r.replica): '$($Config.TestDatabase)' per Autoseed verteilt – $($r.sync_state)."
        } elseif ("$($r.seed_state)" -eq 'FAILED') {
            Write-RtfError -Rtb $Rtb -Msg "  $($r.replica): Autoseeding fehlgeschlagen – $($r.seed_failure) (Fehler $($r.seed_error))."
            Write-RtfError -Rtb $Rtb -Msg "    Prüfen: Endpoint-Verbindung (Schritt 4), gleiche Daten-/Log-Pfade auf dem Secondary, Errorlog des Secondary."
        } else {
            $state = if ("$($r.seed_state)") { "$($r.seed_state)" } else { 'kein Seeding gestartet' }
            Write-RtfWarn -Rtb $Rtb -Msg "  $($r.replica): nach 3 Minuten nicht synchron – Seeding: $state, Sync: $(if ("$($r.sync_state)") { $r.sync_state } else { '-' })."
            if ($state -eq 'kein Seeding gestartet') {
                Write-RtfWarn -Rtb $Rtb -Msg "    Meist keine Endpoint-Verbindung zwischen den Replicas (Schritt 4) oder Secondary nicht beigetreten."
            }
        }
    }

    try {
        $agStatus = Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred `
            -Query "SELECT ag.name, ags.primary_replica, ags.synchronization_health_desc
                    FROM sys.availability_groups ag
                    JOIN sys.dm_hadr_availability_group_states ags ON ag.group_id = ags.group_id
                    WHERE ag.name = N'$($Config.AGName)'" `
            -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($agStatus) {
            Write-RtfSuccess -Rtb $Rtb -Msg "AG '$($agStatus.name)'  |  Sync: $($agStatus.synchronization_health_desc)  |  Primary: $($agStatus.primary_replica)"
        } else {
            Write-RtfWarn -Rtb $Rtb -Msg "AG-Status noch nicht abfragbar – Seeding läuft möglicherweise noch."
        }
        $replicas = Invoke-DbaQuery -SqlInstance $primaryInstance -SqlCredential $sqlCred `
            -Query "SELECT ar.replica_server_name, ars.role_desc, ars.synchronization_state_desc
                    FROM sys.availability_replicas ar
                    JOIN sys.dm_hadr_availability_replica_states ars ON ar.replica_id = ars.replica_id
                    JOIN sys.availability_groups ag ON ag.group_id = ar.group_id
                    WHERE ag.name = N'$($Config.AGName)'" `
            -ErrorAction SilentlyContinue
        foreach ($r in $replicas) {
            Write-RtfInfo -Rtb $Rtb -Msg "  Replica: $($r.replica_server_name)  |  Rolle: $($r.role_desc)  |  Sync: $($r.synchronization_state_desc)"
        }
    } catch {
        Write-RtfWarn -Rtb $Rtb -Msg "Status-Abfrage fehlgeschlagen – $_"
    }

    $BtnOK.Enabled = $true
    Write-RtfSuccess -Rtb $Rtb -Msg 'Fertig.'

    # ------------------------------------------------------------------ #
    # 10. SPN-Prüfung via setspn                                          #
    # ------------------------------------------------------------------ #
    Write-RtfSection -Rtb $Rtb -Msg 'Schritt 10: SPN-Prüfung'
    try {
        # Dienstkonto ermitteln – aktuelles Konto aus Konfiguration oder Original
        $spnAccount = if ($Config.ServiceAccount) { $Config.ServiceAccount } else { $script:originalServiceAccount }

        if (-not $spnAccount) {
            Write-RtfWarn -Rtb $Rtb -Msg '  Kein Dienstkonto bekannt – SPN-Prüfung übersprungen.'
        } else {
            Write-RtfInfo -Rtb $Rtb -Msg "  Prüfe SPNs für Konto: $spnAccount"

            # setspn -L gibt alle registrierten SPNs des Kontos zurück. Ohne Domänen-Leserecht
            # (oder ohne setspn.exe) schlägt die Abfrage fehl – das ist kein Setup-Fehler:
            # dann warnen und alle benötigten SPNs für das AD-Team ausgeben.
            # EAP lokal auf Continue, sonst macht 2>&1 unter PS 5.1 jede stderr-Zeile zur Ausnahme.
            $spnQueryOk     = $false
            $spnQueryError  = ''
            $registeredSpns = @()
            try {
                $eapBefore = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                try {
                    $setspnOutput = @(& setspn -L $spnAccount 2>&1 | ForEach-Object { "$_" })
                    $setspnExit   = $LASTEXITCODE
                } finally {
                    $ErrorActionPreference = $eapBefore
                }
                # Erfolgreiche Abfrage: Exit 0 und die Kopfzeile "Registered ServicePrincipalNames for ..."
                # (deutsch: "Registrierte Dienstprinzipalnamen für ...")
                if ($setspnExit -eq 0 -and ($setspnOutput -match 'ServicePrincipalNames|Dienstprinzipalnamen')) {
                    $spnQueryOk     = $true
                    $registeredSpns = @($setspnOutput |
                        Where-Object { $_ -match 'MSSQLSvc' } |
                        ForEach-Object { $_.Trim().ToLower() })
                } else {
                    $spnQueryError = (($setspnOutput | Where-Object { $_.Trim() }) -join ' ').Trim()
                    if (-not $spnQueryError) { $spnQueryError = "setspn Exitcode $setspnExit" }
                }
            } catch {
                $spnQueryError = "$_"
            }

            if ($spnQueryOk) {
                Write-RtfInfo -Rtb $Rtb -Msg "  Gefundene MSSQLSvc-SPNs: $(if($registeredSpns){"$($registeredSpns.Count)"}else{'keine'})"
            } else {
                Write-RtfWarn -Rtb $Rtb -Msg "  SPNs konnten nicht abgefragt werden (fehlendes Domänen-Leserecht?): $spnQueryError"
                Write-RtfWarn -Rtb $Rtb -Msg "  Vorhandene SPNs sind daher unbekannt – alle benötigten SPNs werden für das AD-Team aufgelistet."
            }

            # Erwartete SPNs berechnen: pro Node je FQDN+Port und Hostname+Port
            # sowie für den Listener
            $missingSpns  = [System.Collections.Generic.List[string]]::new()
            $sqlPort      = 1433   # Standard SQL-Port – bei benannten Instanzen ggf. anpassen

            # DNS-Suffix der Domäne ermitteln
            $dnsSuffix = ''
            try {
                $dnsSuffix = ([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()).DomainName
            } catch { }

            $checkTargets = [System.Collections.Generic.List[string]]::new()

            # Nodes
            foreach ($nc in $activeNodes) {
                if (-not $nc.Hostname) { continue }
                $hostShort = $nc.Hostname.ToLower()
                $checkTargets.Add("MSSQLSvc/${hostShort}:${sqlPort}")
                if ($dnsSuffix) {
                    $checkTargets.Add("MSSQLSvc/${hostShort}.${dnsSuffix}:${sqlPort}")
                }
            }

            # Listener
            if ($Config.ListenerName) {
                $ln = $Config.ListenerName.ToLower()
                $lp = $Config.ListenerPort
                $checkTargets.Add("MSSQLSvc/${ln}:${lp}")
                if ($dnsSuffix) {
                    $checkTargets.Add("MSSQLSvc/${ln}.${dnsSuffix}:${lp}")
                }
            }

            foreach ($expected in $checkTargets) {
                if (-not $spnQueryOk) {
                    Write-RtfWarn -Rtb $Rtb -Msg "  BENÖTIGT  $expected"
                    $missingSpns.Add($expected)
                    continue
                }
                $found = $registeredSpns | Where-Object { $_ -eq $expected.ToLower() }
                if ($found) {
                    Write-RtfSuccess -Rtb $Rtb -Msg "  OK  $expected"
                } else {
                    Write-RtfWarn -Rtb $Rtb -Msg "  FEHLT  $expected"
                    $missingSpns.Add($expected)
                }
            }

            # Fehlende (bzw. nicht prüfbare) SPNs – Ausgabe im Log und Textdatei für AD-Team
            if ($missingSpns.Count -gt 0) {
                Write-RtfSection -Rtb $Rtb -Msg "SPN-Befehle – Ausführung durch AD-Team erforderlich"
                if ($spnQueryOk) {
                    Write-RtfWarn -Rtb $Rtb -Msg "  $($missingSpns.Count) SPN(s) fehlen. Ohne korrekte SPNs schlägt die"
                    Write-RtfWarn -Rtb $Rtb -Msg "  Windows-Authentifizierung mit SSPI-Kontextfehler fehl."
                } else {
                    Write-RtfWarn -Rtb $Rtb -Msg "  $($missingSpns.Count) SPN(s) benötigt, Bestand nicht prüfbar. setspn -S legt nur an,"
                    Write-RtfWarn -Rtb $Rtb -Msg "  was noch fehlt; bereits vorhandene SPNs meldet es als Duplikat."
                }
                Write-RtfInfo   -Rtb $Rtb -Msg "  Folgende Befehle müssen durch einen Domänen-Admin ausgeführt werden:"
                Write-RtfInfo   -Rtb $Rtb -Msg ""
                foreach ($spn in $missingSpns) {
                    $cmd = "setspn -S $spn $spnAccount"
                    Write-RtfLog -Rtb $Rtb -Message "  $cmd" `
                        -Color ([System.Drawing.Color]::FromArgb(180, 255, 180)) -Bold
                }
                Write-RtfInfo -Rtb $Rtb -Msg ""
                Write-RtfInfo -Rtb $Rtb -Msg "  Prüfung nach dem Setzen:"
                Write-RtfLog  -Rtb $Rtb -Message "  setspn -L $spnAccount" `
                    -Color ([System.Drawing.Color]::FromArgb(180, 255, 180)) -Bold

                # ---- Textdatei für AD-Team erstellen ----
                try {
                    $spnDir  = 'C:\System\WinSrvLog\MSSQL'
                    if (-not (Test-Path -LiteralPath $spnDir)) {
                        New-Item -ItemType Directory -Path $spnDir -Force | Out-Null
                    }
                    $spnFile = Join-Path $spnDir ("AlwaysOn_SPN_ADTeam_{0}.txt" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

                    $adLines = [System.Collections.Generic.List[string]]::new()
                    $adLines.Add('=' * 72)
                    $adLines.Add('SPN-Anforderung fuer SQL Server AlwaysOn')
                    $adLines.Add('Erstellt: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
                    $adLines.Add('Cluster : ' + $Config.ClusterName)
                    $adLines.Add('AG-Name : ' + $Config.AGName)
                    $adLines.Add('Konto   : ' + $spnAccount)
                    $adLines.Add('=' * 72)
                    $adLines.Add('')
                    $adLines.Add('Hintergrund:')
                    $adLines.Add('  Fuer SQL Server AlwaysOn mit Windows-Authentifizierung (Kerberos)')
                    $adLines.Add('  muessen fuer das SQL-Dienstkonto Service Principal Names (SPNs)')
                    if ($spnQueryOk) {
                        $adLines.Add('  im Active Directory registriert sein. Die folgenden SPNs fehlen')
                        $adLines.Add('  und muessen durch einen Domänen-Admin gesetzt werden.')
                    } else {
                        $adLines.Add('  im Active Directory registriert sein. Der Bestand konnte vom')
                        $adLines.Add('  SQL-Server aus nicht abgefragt werden (kein Domänen-Leserecht),')
                        $adLines.Add('  daher sind ALLE benoetigten SPNs aufgefuehrt. setspn -S legt nur')
                        $adLines.Add('  fehlende an; bereits vorhandene werden als Duplikat gemeldet.')
                    }
                    $adLines.Add('')
                    $adLines.Add('Ausfuehren als Domänen-Admin (eine Zeile pro Befehl):')
                    $adLines.Add('-' * 72)
                    foreach ($spn in $missingSpns) {
                        $adLines.Add("setspn -S $spn $spnAccount")
                    }
                    $adLines.Add('-' * 72)
                    $adLines.Add('')
                    $adLines.Add('Prüfung nach dem Setzen:')
                    $adLines.Add("  setspn -L $spnAccount")
                    $adLines.Add('')
                    $adLines.Add('Erwartete Ausgabe: Alle oben aufgeführten SPNs müssen gelistet sein.')
                    $adLines.Add('')
                    $adLines.Add('Bei Rückfragen: SQL-DBA-Team')
                    $adLines.Add('=' * 72)

                    $adLines | Set-Content -LiteralPath $spnFile -Encoding UTF8
                    Write-RtfSuccess -Rtb $Rtb -Msg "  AD-Team Anforderungsdatei gespeichert: $spnFile"
                    $statusLabel.Text = "SPN-Datei: $spnFile"
                } catch {
                    Write-RtfError -Rtb $Rtb -Msg "  AD-Team Datei konnte nicht geschrieben werden: $_"
                }
            } else {
                Write-RtfSuccess -Rtb $Rtb -Msg "  Alle erwarteten SPNs sind registriert – kein SSPI-Problem zu erwarten."
            }
        }
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "  SPN-Prüfung fehlgeschlagen: $_"
    }

    # ------------------------------------------------------------------ #
    # Cleanup: Temporäres Setup-Login entfernen (falls angelegt)          #
    # ------------------------------------------------------------------ #
    if ($script:setupLoginName) {
        Write-RtfSection -Rtb $Rtb -Msg 'Cleanup: Temporäres SQL-Login entfernen'
        Remove-SetupCredential -SqlCred $sqlCred -Rtb $Rtb
    }
    # Mixed-Mode, den das Tool eingeschaltet hat, wieder auf nur Windows-Auth stellen
    Restore-SqlLoginMode -AGName $Config.AGName -PrimaryInstance $primaryInstance -Rtb $Rtb

    if (@($script:vcoToEnable).Count -gt 0) {
        Write-RtfSection -Rtb $Rtb -Msg 'Offen: AD-Computerobjekte'
        Write-RtfWarn -Rtb $Rtb -Msg "  Deaktiviert durch Entfernen von Cluster-Ressourcen: $($script:vcoToEnable -join ', ') – AD-Team muss sie aktivieren, bevor der Listener angelegt werden kann (Details oben)."
        $script:vcoToEnable = @()
    }

    # ------------------------------------------------------------------ #
    # Logfile automatisch schreiben                                        #
    # ------------------------------------------------------------------ #
    $logDir = 'C:\System\WinSrvLog\MSSQL'
    try {
        if (-not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        $logFile = Join-Path $logDir ("AlwaysOn_Setup_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $Rtb.Lines | ForEach-Object { Hide-LogSecret $_ } | Set-Content -LiteralPath $logFile -Encoding UTF8
        Write-RtfInfo -Rtb $Rtb -Msg "Logfile gespeichert: $logFile"
        $statusLabel.Text = "Logfile: $logFile"
    } catch {
        Write-RtfError -Rtb $Rtb -Msg "Logfile konnte nicht geschrieben werden: $_"
    }
}

# ===========================================================================
# WinForms Hauptfenster
# ===========================================================================
$form = New-Object System.Windows.Forms.Form
$form.Text            = 'SQL Server AlwaysOn Setup Tool'
$form.Size            = New-Object System.Drawing.Size(1200, 780)
$form.StartPosition   = 'CenterScreen'
$form.MinimumSize     = New-Object System.Drawing.Size(900, 600)
$form.Font            = New-Object System.Drawing.Font('Segoe UI', 9)

# ---- Toolbar ----
$toolStrip = New-Object System.Windows.Forms.ToolStrip
$toolStrip.Dock = 'Top'

$tsBtnLoad = New-Object System.Windows.Forms.ToolStripButton
$toolStrip.Items.Add($tsBtnLoad) | Out-Null

$toolStrip.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$tsBtnValidate = New-Object System.Windows.Forms.ToolStripButton
$toolStrip.Items.Add($tsBtnValidate) | Out-Null

$toolStrip.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$tsBtnReset = New-Object System.Windows.Forms.ToolStripButton
$tsBtnReset.Enabled = $false
$toolStrip.Items.Add($tsBtnReset) | Out-Null

$toolStrip.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$tsBtnLang = New-Object System.Windows.Forms.ToolStripButton
$tsBtnLang.ToolTipText = 'Switch language / Sprache wechseln'
$toolStrip.Items.Add($tsBtnLang) | Out-Null

$form.Controls.Add($toolStrip)

# ---- TabControl (Erweiterungspunkt für künftige Tabs) ----
$tabControl = New-Object System.Windows.Forms.TabControl
$tabControl.Dock = 'Fill'
$form.Controls.Add($tabControl)

$tabKonfig = New-Object System.Windows.Forms.TabPage
$tabKonfig.Padding = New-Object System.Windows.Forms.Padding(4)
$tabControl.TabPages.Add($tabKonfig)

# ---- Hauptlayout: SplitContainer (liegt jetzt in der TabPage) ----
$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock        = 'Fill'
$split.Orientation = 'Vertical'
# Panel1MinSize vor dem Hinzufügen setzen – Panel2MinSize und SplitterDistance
# erst danach, da .NET die SplitterDistance gegen die Gesamtbreite validiert.

$tabKonfig.Controls.Add($split)
$split.Panel1MinSize = 200
#$split.Panel2MinSize    = 200
$split.SplitterDistance = 420

# ---- Linke Seite: PropertyGrid + Buttons ----
$panelLeft = New-Object System.Windows.Forms.Panel
$panelLeft.Dock = 'Fill'
$split.Panel1.Controls.Add($panelLeft)

$lblGrid = New-Object System.Windows.Forms.Label
$lblGrid.Dock     = 'Top'
$lblGrid.Height   = 24
$lblGrid.Font     = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblGrid.TextAlign = 'MiddleLeft'
$panelLeft.Controls.Add($lblGrid)

$propGrid = New-Object System.Windows.Forms.PropertyGrid
$propGrid.Dock          = 'Fill'
$propGrid.PropertySort  = 'Categorized'
$propGrid.HelpVisible   = $true
$panelLeft.Controls.Add($propGrid)

$panelButtons = New-Object System.Windows.Forms.Panel
$panelButtons.Dock   = 'Bottom'
$panelButtons.Height = 42
$panelLeft.Controls.Add($panelButtons)

$btnOK = New-Object System.Windows.Forms.Button
$btnOK.Size     = New-Object System.Drawing.Size(220, 32)
$btnOK.Location = New-Object System.Drawing.Point(6, 5)
$btnOK.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 215)
$btnOK.ForeColor = [System.Drawing.Color]::White
$btnOK.FlatStyle = 'Flat'
$btnOK.Enabled  = $false
$panelButtons.Controls.Add($btnOK)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Size     = New-Object System.Drawing.Size(100, 32)
$btnClose.Location = New-Object System.Drawing.Point(234, 5)
$btnClose.FlatStyle = 'Flat'
$panelButtons.Controls.Add($btnClose)

$btnContinue = New-Object System.Windows.Forms.Button
$btnContinue.Size      = New-Object System.Drawing.Size(120, 32)
$btnContinue.Location  = New-Object System.Drawing.Point(342, 5)
$btnContinue.BackColor = [System.Drawing.Color]::FromArgb(0, 160, 80)
$btnContinue.ForeColor = [System.Drawing.Color]::White
$btnContinue.FlatStyle = 'Flat'
$btnContinue.Visible   = $false
$btnContinue.Enabled   = $false
$panelButtons.Controls.Add($btnContinue)

# ---- Rechte Seite: RTF-Box ----
$panelRight = New-Object System.Windows.Forms.Panel
$panelRight.Dock = 'Fill'
$split.Panel2.Controls.Add($panelRight)

$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Dock      = 'Top'
$lblLog.Height    = 24
$lblLog.Font      = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblLog.TextAlign = 'MiddleLeft'
$panelRight.Controls.Add($lblLog)

$rtfBox = New-Object System.Windows.Forms.RichTextBox
$rtfBox.Dock      = 'Fill'
$rtfBox.ReadOnly  = $true
$rtfBox.BackColor = [System.Drawing.Color]::FromArgb(18, 18, 18)
$rtfBox.ForeColor = [System.Drawing.Color]::FromArgb(220, 220, 220)
$rtfBox.Font      = New-Object System.Drawing.Font('Consolas', 10)
$rtfBox.ScrollBars = 'Vertical'
$panelRight.Controls.Add($rtfBox)

$panelRtfButtons = New-Object System.Windows.Forms.Panel
$panelRtfButtons.Dock   = 'Bottom'
$panelRtfButtons.Height = 42
$panelRight.Controls.Add($panelRtfButtons)

$btnClearLog = New-Object System.Windows.Forms.Button
$btnClearLog.Size     = New-Object System.Drawing.Size(140, 32)
$btnClearLog.Location = New-Object System.Drawing.Point(6, 5)
$btnClearLog.FlatStyle = 'Flat'
$panelRtfButtons.Controls.Add($btnClearLog)

$btnSaveLog = New-Object System.Windows.Forms.Button
$btnSaveLog.Size     = New-Object System.Drawing.Size(160, 32)
$btnSaveLog.Location = New-Object System.Drawing.Point(154, 5)
$btnSaveLog.FlatStyle = 'Flat'
$panelRtfButtons.Controls.Add($btnSaveLog)

# Nur sichtbar solange das Setup-Login manuell angelegt werden muss
$btnCopySql = New-Object System.Windows.Forms.Button
$btnCopySql.Size      = New-Object System.Drawing.Size(170, 32)
$btnCopySql.Location  = New-Object System.Drawing.Point(322, 5)
$btnCopySql.BackColor = [System.Drawing.Color]::FromArgb(0, 160, 80)
$btnCopySql.ForeColor = [System.Drawing.Color]::White
$btnCopySql.FlatStyle = 'Flat'
$btnCopySql.Visible   = $false
$panelRtfButtons.Controls.Add($btnCopySql)

# ---------------------------------------------------------------------------
# Status-Label unten
# ---------------------------------------------------------------------------
$statusBar = New-Object System.Windows.Forms.StatusStrip
$statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusBar.Items.Add($statusLabel) | Out-Null
$form.Controls.Add($statusBar)

# ---------------------------------------------------------------------------
# Initialize UI with current language
# ---------------------------------------------------------------------------
Update-UILanguage
$statusLabel.Text = T 'StatusReady'

# ---------------------------------------------------------------------------
# Script-globale Config-Variable
# ---------------------------------------------------------------------------
$script:agConfig               = $null
$script:originalServiceAccount = ''   # Beim Einlesen gesetzter Referenzwert
$script:nodeServiceAccounts    = @{}  # Node -> Dienstkonto beim Einlesen
$script:serviceAccountMismatch = $false

# ---------------------------------------------------------------------------
# Funktion: IPv4-Adresse/Subnetzmaske pruefen (vier Oktette, keine Kurzformen)
# ---------------------------------------------------------------------------
function Test-IPv4Address {
    param([string]$Value)
    if (-not $Value -or $Value.Trim() -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $false }
    $addr = $null
    return [System.Net.IPAddress]::TryParse($Value.Trim(), [ref]$addr)
}

# ---------------------------------------------------------------------------
# Funktion: Daten laden und PropertyGrid befüllen
# ---------------------------------------------------------------------------
function Invoke-LoadData {
    $btnOK.Enabled = $false
    $statusLabel.Text = T 'StatusReadingCluster'
    [System.Windows.Forms.Application]::DoEvents()

    try {
        $rawInfo = Get-ClusterAndSqlInfo -Rtb $rtfBox

        $script:rawClusterInfo = $rawInfo   # Originalwerte fuer Reset-Button
        $script:listenerAutoIP = ''
        $script:agConfig = New-Object AgConfig
        $script:agConfig.ClusterName     = $rawInfo['ClusterName']
        $script:agConfig.ListenerName    = $rawInfo['ListenerName']
        $script:agConfig.ListenerIP      = $rawInfo['ListenerIP']
        $script:agConfig.ListenerPort    = [int]$rawInfo['ListenerPort']
        $script:agConfig.ListenerSubnetMask = $rawInfo['ListenerSubnetMask']
        $script:agConfig.AGName          = $rawInfo['AGName']
        $script:agConfig.EndpointPort    = [int]$rawInfo['EndpointPort']
        $script:agConfig.FailoverMode    = $rawInfo['FailoverMode']
        $script:agConfig.SqlMajorVersion  = [int]$rawInfo['SqlMajorVersion']
        $script:agConfig.BackupPreference = 'Primary'   # Secondary nur ab SQL 2025 (Major 17) waehlbar
        $script:agConfig.TestDatabase    = $rawInfo['TestDatabase']
        $script:agConfig.BackupShare     = $rawInfo['BackupShare']
        $script:agConfig.ServiceAccount  = $rawInfo['ServiceAccount']
        $script:agConfig.ServicePassword = ''
        $script:agConfig.AuthMode        = 'Auto'

        # Originalwert für späteren Änderungsvergleich sichern
        $script:originalServiceAccount   = $rawInfo['OriginalServiceAccount']
        $script:serviceAccountMismatch   = [bool]$rawInfo['ServiceAccountMismatch']
        $script:nodeServiceAccounts      = @{}
        foreach ($pair in ("$($rawInfo['NodeServiceAccounts'])" -split '\|' | Where-Object { $_ })) {
            $kv = $pair -split '=', 2
            if ($kv.Count -eq 2) { $script:nodeServiceAccounts[$kv[0].Trim()] = $kv[1].Trim() }
        }

        # Node-Objekte
        $nodes = @($rawInfo['Node1'], $rawInfo['Node2'], $rawInfo['Node3'])
        $insts = @($rawInfo['SqlInstance1'], $rawInfo['SqlInstance2'], $rawInfo['SqlInstance3'])
        $aoSplit = $rawInfo['AlwaysOnStatus'] -split '\|'

        for ($i = 0; $i -lt 3; $i++) {
            if ($nodes[$i]) {
                $nc = New-Object NodeConfig
                $nc.Hostname      = $nodes[$i].Trim()
                $nc.SqlInstance   = $insts[$i].Trim()
                $nc.AlwaysOnStatus = if ($aoSplit.Count -gt $i) { $aoSplit[$i].Trim() } else { 'N/A' }
                switch ($i) {
                    0 { $script:agConfig.Node1 = $nc }
                    1 { $script:agConfig.Node2 = $nc }
                    2 { $script:agConfig.Node3 = $nc }
                }
            }
        }

        $propGrid.SelectedObject = $script:agConfig
        $propGrid.ExpandAllGridItems()
        $btnOK.Enabled = $true
        $tsBtnReset.Enabled = $true
        $statusLabel.Text = T 'StatusEntering' -f $rawInfo['ClusterName']
    } catch {
        Write-RtfError -Rtb $rtfBox -Msg "$(T 'ErrorDatabaseFailed' -f $_)"
        $statusLabel.Text = T 'StatusReadError'
    }
}

# ---------------------------------------------------------------------------
# Event-Handler
# ---------------------------------------------------------------------------

# Toolbar: Neu einlesen
$tsBtnLoad.Add_Click({ Invoke-LoadData })

# Toolbar: Language switch
$tsBtnLang.Add_Click({
    $script:CurrentLang = if ($script:CurrentLang -eq 'DE') { 'EN' } else { 'DE' }
    Update-UILanguage
    $statusLabel.Text = T 'StatusReady'
})

# Toolbar: AD-Konto prüfen
$tsBtnValidate.Add_Click({
    if (-not $script:agConfig -or -not $script:agConfig.ServiceAccount) {
        [System.Windows.Forms.MessageBox]::Show(
            (T 'MsgNoAccount'),
            (T 'MsgTitleAccountCheck'), 'OK', 'Warning') | Out-Null
        return
    }
    $statusLabel.Text = T 'StatusADCheck' -f $script:agConfig.ServiceAccount
    [System.Windows.Forms.Application]::DoEvents()
    Write-RtfInfo -Rtb $rtfBox -Msg (T 'InfoADCheckFor' -f $script:agConfig.ServiceAccount)
    $result = Test-ADAccount -AccountName $script:agConfig.ServiceAccount
    if ($result.Found) {
        Write-RtfSuccess -Rtb $rtfBox -Msg (T 'InfoAccountFound' -f $result.DisplayName, $result.UPN)
        $statusLabel.Text = T 'StatusAccountValid' -f $script:agConfig.ServiceAccount
        [System.Windows.Forms.MessageBox]::Show(
            (T 'MsgAccountFound' -f $result.DisplayName, $result.UPN),
            (T 'MsgTitleADCheck'), 'OK', 'Information') | Out-Null
    } else {
        $errMsg = if ($result.Error) { $result.Error } else { T 'ErrorAccountNotInAD' }
        Write-RtfError -Rtb $rtfBox -Msg "  $(T 'ErrorADCheckFailed' -f $errMsg)"
        $statusLabel.Text = T 'StatusAccountNotFound' -f $script:agConfig.ServiceAccount
        [System.Windows.Forms.MessageBox]::Show(
            (T 'MsgAccountNotFound' -f $errMsg),
            (T 'MsgTitleADCheck'), 'OK', 'Warning') | Out-Null
    }
})

# OK-Button: Konfiguration starten
$btnOK.Add_Click({
    if (-not $script:agConfig) { return }

    # Pflichtfeld-Prüfung
    if (-not $script:agConfig.AGName) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgAGNameRequired'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    if (-not $script:agConfig.ListenerName) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgListenerNameRequired'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    # Manuell eingetragene Listener-Werte normalisieren
    if ($script:agConfig.ListenerIP)         { $script:agConfig.ListenerIP         = $script:agConfig.ListenerIP.Trim() }
    if ($script:agConfig.ListenerSubnetMask) { $script:agConfig.ListenerSubnetMask = $script:agConfig.ListenerSubnetMask.Trim() }
    if ($script:agConfig.ListenerName)       { $script:agConfig.ListenerName       = $script:agConfig.ListenerName.Trim() }
    if ($script:agConfig.ListenerName -eq $script:agConfig.ClusterName) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgListenerIsClusterName'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    if (-not (Test-IPv4Address $script:agConfig.ListenerIP)) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgListenerIPRequired'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    if ($script:agConfig.ListenerPort -lt 1 -or $script:agConfig.ListenerPort -gt 65535) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgListenerPortInvalid'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    if (-not (Test-IPv4Address $script:agConfig.ListenerSubnetMask)) {
        [System.Windows.Forms.MessageBox]::Show((T 'MsgListenerSubnetInvalid'), (T 'MsgTitleError'), 'OK', 'Error') | Out-Null
        return
    }
    if ($script:agConfig.AGName) { $script:agConfig.AGName = $script:agConfig.AGName.Trim() }
    # Vorabprüfung gegen den Cluster: bei jedem Fehler wird nichts gestartet und nichts geändert
    $preflightProblems = @(Invoke-AgSetupPreflight -Config $script:agConfig -Rtb $rtfBox)
    if ($preflightProblems.Count -gt 0) {
        [System.Windows.Forms.MessageBox]::Show(
            (T 'MsgPreflightFailed' -f ($preflightProblems -join "`r`n`r`n")),
            (T 'MsgTitlePreflight'), 'OK', 'Error') | Out-Null
        return
    }
    # Passwort nur prüfen wenn das Konto gegenüber dem Original geändert wurde
    $accountChanged = (
        $script:agConfig.ServiceAccount -and
        $script:originalServiceAccount -and
        ($script:agConfig.ServiceAccount.Trim() -ne $script:originalServiceAccount.Trim())
    )
    if ($accountChanged -and -not $script:agConfig.ServicePassword) {
        $dlg = [System.Windows.Forms.MessageBox]::Show(
            (T 'WarnConfirmPassword' -f $script:agConfig.ServiceAccount),
            (T 'MsgTitlePasswordMissing'), 'YesNo', 'Warning')
        if ($dlg -ne 'Yes') { return }
    }

    $kontoStatus = if ($accountChanged) {
        T 'MsgAccountChangeInfo' -f $script:originalServiceAccount, $script:agConfig.ServiceAccount
    } else {
        T 'MsgAccountNoChange' -f $script:agConfig.ServiceAccount
    }

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        (T 'MsgConfigStarting' -f $script:agConfig.AGName, $script:agConfig.Node1.SqlInstance, $script:agConfig.EndpointPort, $script:agConfig.FailoverMode, $script:agConfig.TestDatabase, $kontoStatus),
        (T 'MsgTitleConfirm'), 'YesNo', 'Question')

    if ($confirm -eq 'Yes') {
        Start-AlwaysOnConfiguration -Config $script:agConfig -Rtb $rtfBox -BtnOK $btnOK
    }
})

# Schließen
$btnClose.Add_Click({ $form.Close() })

# Weiter – nach manuellem Login-Anlegen durch den Anwender
$btnContinue.Add_Click({
    $btnContinue.Enabled = $false
    $statusLabel.Text    = T 'StatusVerifying'

    # SQL-Login auf allen Nodes testen
    $cred    = $script:setupLoginCred
    $allOk   = $true
    $failed  = @()

    foreach ($instance in $script:setupLoginNodes) {
        try {
            $testConn = Connect-DbaInstance -SqlInstance $instance -SqlCredential $cred -ErrorAction Stop
            $testConn.ConnectionContext.Disconnect()
            Write-RtfSuccess -Rtb $rtfBox -Msg (T 'InfoSQLAuthSuccess' -f $instance)
        } catch {
            Write-RtfError -Rtb $rtfBox -Msg (T 'WarnSQLAuthFailedNode' -f $instance, $_)
            $failed += $instance
            $allOk = $false
        }
    }

    if (-not $allOk) {
        Write-RtfError -Rtb $rtfBox -Msg "$(T 'ErrorDatabaseFailed' -f (T 'WarnLoginRetry'))"
        Write-RtfWarn  -Rtb $rtfBox -Msg (T 'WarnLoginRetry')
        $btnContinue.Enabled = $true
        $statusLabel.Text    = T 'StatusSQLAuthFailed'
        return
    }

    # Alle Nodes erreichbar → Konfiguration fortsetzen
    $btnContinue.Visible = $false
    $btnCopySql.Visible  = $false
    $statusLabel.Text    = T 'StatusConfigRunning'
    Write-RtfSuccess -Rtb $rtfBox -Msg (T 'InfoSQLAuthOnAllSuccess')

    Invoke-AlwaysOnSteps -Config $script:agConfig -Rtb $rtfBox -BtnOK $btnOK -SqlCred $cred
})

# Login-T-SQL erneut in die Zwischenablage (z.B. für den nächsten Node)
$btnCopySql.Add_Click({ Copy-SetupSqlToClipboard -Rtb $rtfBox })

# Protokoll leeren
$btnClearLog.Add_Click({ $rtfBox.Clear() })

# Protokoll speichern
$btnSaveLog.Add_Click({
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter   = T 'SaveDialogFilter'
    $dlg.FileName = T 'SaveDialogFileName' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
    if ($dlg.ShowDialog() -eq 'OK') {
        # Nicht SaveFile(): Passwörter des temporären Logins werden vorher maskiert.
        # RTF-Text ist reines ASCII (Sonderzeichen als \'xx / \uN), daher ASCII-Encoding.
        if ($dlg.FileName -like '*.rtf') {
            [System.IO.File]::WriteAllText($dlg.FileName, (Hide-LogSecret $rtfBox.Rtf), [System.Text.Encoding]::ASCII)
        } else {
            [System.IO.File]::WriteAllText($dlg.FileName, (Hide-LogSecret $rtfBox.Text), [System.Text.UTF8Encoding]::new($true))
        }
        Write-RtfInfo -Rtb $rtfBox -Msg (T 'InfoLogfileSaved' -f $dlg.FileName)
    }
})

# Toolbar: Reset AG-Name und Listener-Name
$tsBtnReset.Add_Click({
    if (-not $script:agConfig -or -not $script:rawClusterInfo) { return }
    $script:agConfig.AGName       = $script:rawClusterInfo['AGName']
    $script:agConfig.ListenerName = $script:rawClusterInfo['ListenerName']
    $script:agConfig.ListenerIP   = $script:rawClusterInfo['ListenerIP']
    $script:agConfig.ListenerPort = [int]$script:rawClusterInfo['ListenerPort']
    $script:agConfig.ListenerSubnetMask = $script:rawClusterInfo['ListenerSubnetMask']
    $propGrid.Refresh()
    $script:listenerAutoIP = ''
    Write-RtfInfo -Rtb $rtfBox -Msg (T 'InfoResetDone')
})

# PropertyGrid: Änderung verfolgen (Konto-Warnung + IP-Check)
$propGrid.Add_PropertyValueChanged({
    param($sender, $e)
    if ($e.ChangedItem.PropertyDescriptor.Name -eq 'ServiceAccount') {
        $statusLabel.Text = T 'StatusServiceAccountChanged'
        Write-RtfWarn -Rtb $rtfBox -Msg (T 'WarnAccountValidationFailed' -f $script:agConfig.ServiceAccount)
    }
    if ($e.ChangedItem.PropertyDescriptor.Name -eq 'ListenerName') {
        # Automatisch gesetzt gilt: aus DNS übernommen oder beim Einlesen aus der AG-Rolle erkannt
        $autoIp = if ($script:listenerAutoIP) { $script:listenerAutoIP } elseif ($script:rawClusterInfo) { "$($script:rawClusterInfo['ListenerIP'])" } else { '' }
        $script:listenerAutoIP = Update-ListenerIpFromDns -Config $script:agConfig -AutoIP $autoIp -Rtb $rtfBox
        $propGrid.Refresh()
    }
    if ($e.ChangedItem.PropertyDescriptor.Name -eq 'ListenerIP') {
        $ip = $script:agConfig.ListenerIP
        if ($ip -and -not (Test-IPv4Address $ip)) {
            Write-RtfWarn -Rtb $rtfBox -Msg (T 'MsgListenerIPRequired')
        } elseif ($ip) {
            try {
                $resolved = [System.Net.Dns]::GetHostEntry($ip)
                Write-RtfInfo -Rtb $rtfBox -Msg (T 'InfoIPCheckOK' -f $ip, $resolved.HostName)
            } catch {
                Write-RtfWarn -Rtb $rtfBox -Msg (T 'WarnIPCheckFail' -f $ip)
            }
        }
    }
})

# Form Shown: SplitterDistance beim ersten Anzeigen korrekt setzen (Fenster hat jetzt echte Breite)
$form.Add_Shown({
    $w = $split.Width
    if ($w -gt 0) {
        $target = [int]($w * 0.35)
        if ($target -gt $split.Panel1MinSize) {
            $split.SplitterDistance = $target
        }
    }
})

# Form Resize: SplitterDistance proportional halten (35 % linke Seite)
$form.Add_Resize({
    $w = $split.Width
    if ($w -gt 0) {
        $target = [int]($w * 0.35)
        if ($target -gt $split.Panel1MinSize -and ($w - $target) -gt $split.Panel2MinSize) {
            $split.SplitterDistance = $target
        }
    }
})

# Form Load: Modul-Status melden, ggf. Neustart fordern, dann Daten einlesen
$form.Add_Load({
    Write-RtfSection -Rtb $rtfBox -Msg (T 'SectionModuleReqs')

    # Modul-Fehler anzeigen
    if ($script:moduleErrors.Count -gt 0) {
        foreach ($err in $script:moduleErrors) {
            Write-RtfError -Rtb $rtfBox -Msg $err
        }
        $btnOK.Enabled = $false
        $statusLabel.Text = T 'StatusModuleError'
        [System.Windows.Forms.MessageBox]::Show(
            ($script:moduleErrors -join "`n`n"),
            (T 'MsgTitleModuleInstallFailed'), 'OK', 'Error') | Out-Null
        return
    }

    # Module vorhanden – Status protokollieren
    $fcVer  = (Get-Module -Name FailoverClusters -ErrorAction SilentlyContinue).Version
    $dbaVer = (Get-Module -Name dbatools         -ErrorAction SilentlyContinue).Version
    Write-RtfSuccess -Rtb $rtfBox -Msg (T 'InfoModuleVersion' -f 'FailoverClusters', $fcVer)
    Write-RtfSuccess -Rtb $rtfBox -Msg (T 'InfoModuleVersion' -f 'dbaTools', $dbaVer)

    # Neustart der Session erforderlich?
    if ($script:restartRequired) {
        $msg = T 'WarnModuleRestartNeeded'
        Write-RtfWarn -Rtb $rtfBox -Msg $msg
        $statusLabel.Text = T 'StatusRestartRequired'
        [System.Windows.Forms.MessageBox]::Show(
            $msg, (T 'MsgTitleRestartRequired'), 'OK', 'Warning') | Out-Null
        $btnOK.Enabled = $false
        return
    }

    # Alles bereit – Cluster-Daten einlesen
    Invoke-LoadData
})

# ---------------------------------------------------------------------------
# Anwendung starten
# ---------------------------------------------------------------------------
Write-RtfSection -Rtb $rtfBox -Msg (T 'AppVersion' -f $script:Version)
[System.Windows.Forms.Application]::Run($form)