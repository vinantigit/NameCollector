targetScope = 'resourceGroup'

@description('Azure region for all resources.')
param location string = resourceGroup().location

@description('Base name used to generate unique resource names.')
@minLength(3)
@maxLength(18)
param appName string = 'namecollector'

@description('Entra ID App Registration Client ID used for App Service Easy Auth.')
param entraClientId string

@description('Entra ID Tenant ID.')
param entraTenantId string = tenant().tenantId

@description('App Service Plan SKU.')
param appServicePlanSku string = 'B1'

var uniqueSuffix = uniqueString(resourceGroup().id)
var webAppName = '${appName}-web-${uniqueSuffix}'
var planName = '${appName}-plan-${uniqueSuffix}'
var sqlServerName = '${appName}-sql-${uniqueSuffix}'
var sqlDbName = 'NameCollectorDb'
var scriptIdentityName = '${appName}-sqlinit-id-${uniqueSuffix}'

// 1. User-Assigned Managed Identity for SQL Database User Provisioning Script
resource scriptIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: scriptIdentityName
  location: location
}

// 2. Linux App Service Plan
resource appServicePlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: planName
  location: location
  kind: 'linux'
  sku: {
    name: appServicePlanSku
  }
  properties: {
    reserved: true
  }
}

// 3. Linux App Service with System-Assigned Managed Identity
resource webApp 'Microsoft.Web/sites@2023-12-01' = {
  name: webAppName
  location: location
  kind: 'app,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|8.0'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      connectionStrings: [
        {
          name: 'DefaultConnection'
          connectionString: 'Server=tcp:${sqlServer.properties.fullyQualifiedDomainName},1433;Initial Catalog=${sqlDbName};Encrypt=True;TrustServerCertificate=False;Connection Timeout=30;Authentication=Active Directory Default;'
          type: 'SQLAzure'
        }
      ]
    }
  }
}

// 4. App Service Easy Auth (Entra ID Login Required)
resource authSettings 'Microsoft.Web/sites/config@2023-12-01' = {
  parent: webApp
  name: 'authsettingsV2'
  properties: {
    platform: {
      enabled: true
      runtimeVersion: '~1'
    }
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'RedirectToLoginPage'
      redirectToProvider: 'azureactivedirectory'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          openIdIssuer: '${environment().authentication.loginEndpoint}${entraTenantId}/v2.0'
          clientId: entraClientId
        }
        validation: {
          allowedAudiences: [
            entraClientId
            'api://${entraClientId}'
          ]
        }
      }
    }
  }
}

// 5. Entra-Only Azure SQL Server (UAMI set as Entra Admin)
resource sqlServer 'Microsoft.Sql/servers@2023-08-01-preview' = {
  name: sqlServerName
  location: location
  properties: {
    version: '12.0'
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: true
      login: scriptIdentity.name
      sid: scriptIdentity.properties.principalId
      tenantId: entraTenantId
      principalType: 'Application'
    }
  }
}

// Allow Azure Services (including App Service & Deployment Script container)
resource allowAzureServices 'Microsoft.Sql/servers/firewallRules@2023-08-01-preview' = {
  parent: sqlServer
  name: 'AllowAllWindowsAzureIps'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// 6. Azure SQL Database (Serverless General Purpose for cost efficiency)
resource sqlDb 'Microsoft.Sql/servers/databases@2023-08-01-preview' = {
  parent: sqlServer
  name: sqlDbName
  location: location
  sku: {
    name: 'GP_S_Gen5'
    tier: 'GeneralPurpose'
    family: 'Gen5'
    capacity: 1
  }
  properties: {
    collation: 'SQL_Latin1_General_CP1_CI_AS'
    autoPauseDelay: 60
    minCapacity: json('0.5')
  }
}

// 7. Deployment Script: Grant Web App Managed Identity access to SQL DB
resource grantSqlAccessScript 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'grant-webapp-sql-access'
  location: location
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${scriptIdentity.id}': {}
    }
  }
  dependsOn: [
    sqlDb
    allowAzureServices
  ]
  properties: {
    azCliVersion: '2.64.0'
    retentionInterval: 'PT1H'
    timeout: 'PT15M'
    cleanupPreference: 'OnSuccess'
    environmentVariables: [
      {
        name: 'SQL_SERVER_FQDN'
        value: sqlServer.properties.fullyQualifiedDomainName
      }
      {
        name: 'SQL_DB_NAME'
        value: sqlDbName
      }
      {
        name: 'WEB_APP_NAME'
        value: webApp.name
      }
      {
        name: 'WEB_APP_PRINCIPAL_ID'
        value: webApp.identity.principalId
      }
    ]
    scriptContent: '''
      set -e
      echo "Installing ODBC Driver 18 and pyodbc..."
      apt-get update -qq
      ACCEPT_EULA=Y apt-get install -y -qq msodbcsql18 unixodbc-dev gcc g++ python3-dev
      pip install -q pyodbc azure-identity

      python3 - << 'EOF'
      import os
      import struct
      import pyodbc
      from azure.identity import DefaultAzureCredential

      server = os.environ["SQL_SERVER_FQDN"]
      database = os.environ["SQL_DB_NAME"]
      webapp_name = os.environ["WEB_APP_NAME"]

      credential = DefaultAzureCredential()
      token_bytes = credential.get_token("https://database.windows.net/.default").token.encode("UTF-16-LE")
      token_struct = struct.pack(f"<I{len(token_bytes)}s", len(token_bytes), token_bytes)

      conn_str = (
          f"Driver={{ODBC Driver 18 for SQL Server}};"
          f"Server=tcp:{server},1433;"
          f"Database={database};"
          f"Encrypt=yes;TrustServerCertificate=no;Connection Timeout=30;"
      )

      SQL_COPT_SS_ACCESS_TOKEN = 1256
      conn = pyodbc.connect(conn_str, attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token_struct})
      conn.autocommit = True
      cursor = conn.cursor()

      tsql = f"""
      IF NOT EXISTS (SELECT * FROM sys.database_principals WHERE name = N'{webapp_name}')
      BEGIN
          CREATE USER [{webapp_name}] FROM EXTERNAL PROVIDER;
      END
      ALTER ROLE db_datareader ADD MEMBER [{webapp_name}];
      ALTER ROLE db_datawriter ADD MEMBER [{webapp_name}];
      ALTER ROLE db_ddladmin ADD MEMBER [{webapp_name}];
      """

      cursor.execute(tsql)
      print(f"Successfully provisioned SQL user and roles for {webapp_name}.")
      cursor.close()
      conn.close()
      EOF
    '''
  }
}

output webAppName string = webApp.name
output webAppUrl string = 'https://${webApp.properties.defaultHostName}'
output sqlServerFqdn string = sqlServer.properties.fullyQualifiedDomainName
