using './main.bicep'

param location = 'eastus'
param timeZone = 'Eastern Standard Time'
param startHour = 8
param stopHour = 18
param onTheseDays = [
  'Monday'
  'Tuesday'
  'Wednesday'
  'Thursday'
  'Friday'
]
param tags = {
  environment: 'dev'
  managed_by: 'bicep'
}
