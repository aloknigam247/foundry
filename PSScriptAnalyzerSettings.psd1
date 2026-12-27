@{
    ExcludeRules = @("PSUseShouldProcessForStateChangingFunctions")
    Rules = @{
        PSPlaceCloseBrace = @{
            Enable = $true
            IgnoreOneLineBlock = $true
            NewLineAfter = $false
            NoEmptyLineBefore = $false
        }
        PSPlaceOpenBrace = @{
            Enable = $true
            IgnoreOneLineBlock = $true
            NewLineAfter = $true
            OnSameLine = $true
        }
        PSUseConsistentIndentation = @{
            Enable = $true
            IndentationSize = 4
            Kind = "space"
            PipelineIndentation = "IncreaseIndentationForFirstPipeline"
        }
        PSUseConsistentWhitespace = @{
            CheckInnerBrace = $true
            CheckOpenBrace = $true
            CheckOpenParen = $true
            CheckOperator = $true
            CheckParameter = $false
            CheckPipe = $true
            CheckPipeForRedundantWhitespace = $false
            CheckSeparator = $true
            Enable = $true
            IgnoreAssignmentOperatorInsideHashTable = $true
        }
    }
    Severity = @("Error", "ParseError", "Warning")
}
