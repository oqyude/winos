Describe "State.ps1" {
    BeforeAll {
        . (Join-Path $PSScriptRoot "../src/modules/common/State.ps1")
        $script:TestDir = Join-Path $env:TEMP "winos-state-test"
        if (Test-Path $script:TestDir) {
            Remove-Item $script:TestDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $script:TestDir -Force | Out-Null
    }
    AfterAll {
        if (Test-Path $script:TestDir) {
            Remove-Item $script:TestDir -Recurse -Force
        }
    }

    Context "Get-SymlinkSubState" {
        It "missing: returns exists=false, kind=missing" {
            $result = Get-SymlinkSubState -From "X:\nonexistent\src" -To "X:\nonexistent\dst"
            $result.exists | Should -Be $false
            $result.kind | Should -Be 'missing'
            $result.target | Should -BeNullOrEmpty
            $result.matches | Should -Be $false
        }

        It "symlink match: returns exists=true, kind=symlink, matches=true" {
            $src = Join-Path $script:TestDir "src.txt"
            $dst = Join-Path $script:TestDir "link.txt"
            "x" | Out-File -FilePath $src -Encoding utf8
            New-Item -ItemType SymbolicLink -Path $dst -Value $src -Force | Out-Null

            $result = Get-SymlinkSubState -From $src -To $dst
            $result.exists | Should -Be $true
            $result.kind | Should -Be 'symlink'
            $result.matches | Should -Be $true
        }

        It "symlink drift: returns kind=symlink, matches=false" {
            $realSrc = Join-Path $script:TestDir "real.txt"
            $wrongSrc = Join-Path $script:TestDir "wrong.txt"
            $dst = Join-Path $script:TestDir "link.txt"
            "x" | Out-File -FilePath $realSrc -Encoding utf8
            "y" | Out-File -FilePath $wrongSrc -Encoding utf8
            New-Item -ItemType SymbolicLink -Path $dst -Value $wrongSrc -Force | Out-Null

            $result = Get-SymlinkSubState -From $realSrc -To $dst
            $result.kind | Should -Be 'symlink'
            $result.matches | Should -Be $false
        }

        It "regular file: returns kind=file" {
            $src = Join-Path $script:TestDir "src.txt"
            $dst = Join-Path $script:TestDir "regular.txt"
            "x" | Out-File -FilePath $src -Encoding utf8
            "y" | Out-File -FilePath $dst -Encoding utf8

            $result = Get-SymlinkSubState -From $src -To $dst
            $result.kind | Should -Be 'file'
            $result.exists | Should -Be $true
        }

        It "regular dir: returns kind=directory" {
            $src = Join-Path $script:TestDir "src"
            $dst = Join-Path $script:TestDir "dir"
            New-Item -ItemType Directory -Path $src -Force | Out-Null
            New-Item -ItemType Directory -Path $dst -Force | Out-Null

            $result = Get-SymlinkSubState -From $src -To $dst
            $result.kind | Should -Be 'directory'
        }

        It "broken symlink: returns kind=broken-symlink" {
            $src = Join-Path $script:TestDir "nonexistent.txt"
            $target = Join-Path $script:TestDir "temporary-target.txt"
            $dst = Join-Path $script:TestDir "broken.lnk"
            # Windows PowerShell 5.1 refuses to create a link to a missing
            # target, so link to a real file and then delete the target.
            "x" | Out-File -FilePath $target -Encoding utf8
            New-Item -ItemType SymbolicLink -Path $dst -Value $target -Force -ErrorAction Stop | Out-Null
            Remove-Item -LiteralPath $target -Force -ErrorAction Stop

            $result = Get-SymlinkSubState -From $src -To $dst
            $result.kind | Should -Be 'broken-symlink'
        }
    }

    Context "Compare-State" {
        It "missing → create" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\nonexistent"
                to        = "X:\nonexistent\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\nonexistent\a"
                        to    = "X:\nonexistent\dst\a"
                        state = [PSCustomObject]@{ exists = $false; kind = 'missing'; target = $null; matches = $false }
                    }
                )
            }
            $result = Compare-State -EntryState $entry
            $result.subentries[0].action | Should -Be 'create'
        }

        It "symlink match → noop" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $true; kind = 'symlink'; target = "X:\src\a"; matches = $true }
                    }
                )
            }
            $result = Compare-State -EntryState $entry
            $result.subentries[0].action | Should -Be 'noop'
        }

        It "symlink drift → replace" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $true; kind = 'symlink'; target = "X:\old"; matches = $false }
                    }
                )
            }
            $result = Compare-State -EntryState $entry
            $result.subentries[0].action | Should -Be 'replace'
        }

        It "regular file → conflict" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $true; kind = 'file'; target = $null; matches = $false }
                    }
                )
            }
            $result = Compare-State -EntryState $entry
            $result.subentries[0].action | Should -Be 'conflict'
        }
    }

    Context "Compare-State with Desired=missing (enabled=false)" {
        It "missing + desired=missing → noop" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $false; kind = 'missing'; target = $null; matches = $false }
                    }
                )
            }
            $result = Compare-State -EntryState $entry -Desired 'missing'
            $result.subentries[0].action | Should -Be 'noop'
        }

        It "symlink + desired=missing → drop" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $true; kind = 'symlink'; target = "X:\src\a"; matches = $true }
                    }
                )
            }
            $result = Compare-State -EntryState $entry -Desired 'missing'
            $result.subentries[0].action | Should -Be 'drop'
        }

        It "regular file + desired=missing → drop" {
            $entry = [PSCustomObject]@{
                name      = "TestApp"
                method    = "symlink"
                from      = "X:\src"
                to        = "X:\dst"
                subentries = @(
                    [PSCustomObject]@{
                        from  = "X:\src\a"
                        to    = "X:\dst\a"
                        state = [PSCustomObject]@{ exists = $true; kind = 'file'; target = $null; matches = $false }
                    }
                )
            }
            $result = Compare-State -EntryState $entry -Desired 'missing'
            $result.subentries[0].action | Should -Be 'drop'
        }

        It "drop actually removes the symlink" {
            $src = Join-Path $script:TestDir "src-for-drop"
            $dst = Join-Path $script:TestDir "link-for-drop"
            New-Item -ItemType Directory -Path $src -Force | Out-Null
            "x" | Out-File -FilePath (Join-Path $src "f.txt") -Encoding utf8
            New-Item -ItemType SymbolicLink -Path $dst -Value $src -Force | Out-Null

            Test-Path $dst | Should -Be $true

            $entry = [PSCustomObject]@{
                name      = "DropTest"
                method    = "symlink"
                from      = $src
                to        = $dst
                subentries = @(
                    [PSCustomObject]@{
                        from  = $src
                        to    = $dst
                        state = Get-SymlinkSubState -From $src -To $dst
                    }
                )
            }
            $categorized = Compare-State -EntryState $entry -Desired 'missing'
            $results = Invoke-SafeAction -EntryState $categorized

            $results[0].status | Should -Be 'removed'
            Test-Path $dst | Should -Be $false
            # Source directory must NOT be touched
            Test-Path (Join-Path $src "f.txt") | Should -Be $true
        }
    }

    Context "Invoke-SafeAction replace" {
        It "replace with -Force unlinks a drifted file symlink without deleting the old target" {
            $oldSrc = Join-Path $script:TestDir "old-src.txt"
            $newSrc = Join-Path $script:TestDir "new-src.txt"
            $dst = Join-Path $script:TestDir "drifted-file-link.txt"
            "old" | Out-File -FilePath $oldSrc -Encoding utf8
            "new" | Out-File -FilePath $newSrc -Encoding utf8
            New-Item -ItemType SymbolicLink -Path $dst -Value $oldSrc -Force -ErrorAction Stop | Out-Null

            $entry = [PSCustomObject]@{
                name      = "ReplaceFileLink"
                method    = "symlink"
                subentries = @(
                    [PSCustomObject]@{
                        from  = $newSrc
                        to    = $dst
                        state = Get-SymlinkSubState -From $newSrc -To $dst
                        action = 'replace'
                    }
                )
            }
            $results = Invoke-SafeAction -EntryState $entry -Force

            $results[0].status | Should -Be 'replaced'
            $results[0].note   | Should -Be 'SymbolicLink'
            # The old target (a file) must survive: only the symlink was removed.
            Test-Path -LiteralPath $oldSrc | Should -BeTrue
            (Get-Content -LiteralPath $oldSrc -Raw).Trim() | Should -Be 'old'
            (Get-Content -LiteralPath $dst -Raw).Trim() | Should -Be 'new'
            Test-Path -LiteralPath $newSrc | Should -BeTrue
        }
    }

    Context "Get-ReconcileOutcome" {
        It "returns 0 for empty results" {
            Get-ReconcileOutcome -Results @() | Should -Be 0
        }

        It "returns 0 for successful and already-correct results" {
            $results = @(
                [PSCustomObject]@{ status = 'created';  note = 'Junction' }
                [PSCustomObject]@{ status = 'replaced'; note = 'Junction' }
                [PSCustomObject]@{ status = 'resolved'; note = 'Junction' }
                [PSCustomObject]@{ status = 'removed';  note = $null }
                [PSCustomObject]@{ status = 'skipped';  note = 'already correct' }
            )
            Get-ReconcileOutcome -Results $results | Should -Be 0
        }

        It "returns 0 for a single non-noop success" {
            $results = @([PSCustomObject]@{ status = 'created'; note = 'Junction' })
            Get-ReconcileOutcome -Results $results | Should -Be 0
        }

        It "returns 1 for a failed result" {
            $results = @([PSCustomObject]@{ status = 'failed'; note = 'source does not exist' })
            Get-ReconcileOutcome -Results $results | Should -Be 1
        }

        It "returns 1 for a skip that still needs -Force" {
            $drift = @([PSCustomObject]@{ status = 'skipped'; note = 'drift, --force required' })
            $conflict = @([PSCustomObject]@{ status = 'skipped'; note = 'target is regular file/dir, --force required' })
            Get-ReconcileOutcome -Results $drift | Should -Be 1
            Get-ReconcileOutcome -Results $conflict | Should -Be 1
        }

        It "returns 1 when a manifest step failed" {
            $steps = @([PSCustomObject]@{ Status = 'failed'; Note = 'robocopy exit 8' })
            Get-ReconcileOutcome -Results @() -StepResults $steps | Should -Be 1
        }

        It "does not fail on skipped manifest sandbox steps" {
            $steps = @([PSCustomObject]@{ Status = 'skipped'; Note = 'sandbox: registry writes disabled' })
            Get-ReconcileOutcome -Results @() -StepResults $steps | Should -Be 0
        }

        It "returns 0 under WhatIf even with unresolved or failed results" {
            $results = @(
                [PSCustomObject]@{ status = 'failed';  note = 'x' }
                [PSCustomObject]@{ status = 'skipped'; note = 'drift, --force required' }
            )
            Get-ReconcileOutcome -Results $results -WhatIf | Should -Be 0
        }
    }

    Context "Resolve-EntryPath" {
        BeforeAll {
            . (Join-Path $PSScriptRoot "../src/init.ps1")
        }

        It "expands $persist, $env:USERPROFILE, and $name" {
            $entry = [PSCustomObject]@{
                name = "TestApp"
                from = '$persist\$name'
                to   = '$env:USERPROFILE\.test'
            }
            $result = Resolve-EntryPath -Entry $entry
            $result.From | Should -Be "$persist\TestApp"
            $result.To   | Should -Be (Join-Path $env:USERPROFILE ".test")
        }
    }

    Context "Get-SymlinkEntryState" {
        It "expands and probes each (from, to) pair" {
            $srcDir = Join-Path $script:TestDir "src1"
            $dstDir = Join-Path $script:TestDir "dst1"
            New-Item -ItemType Directory -Path $srcDir -Force | Out-Null
            New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
            "x" | Out-File -FilePath (Join-Path $srcDir "a.txt") -Encoding utf8
            New-Item -ItemType SymbolicLink -Path (Join-Path $dstDir "a.txt") -Value (Join-Path $srcDir "a.txt") -Force | Out-Null

            $entry = [PSCustomObject]@{
                name     = "TestApp"
                method   = "symlink"
                from     = $srcDir
                to       = $dstDir
                mappings = @(
                    [PSCustomObject]@{ from = "a.txt"; to = "a.txt" }
                )
            }
            $result = Get-SymlinkEntryState -Entry $entry
            $result.subentries.Count | Should -Be 1
            $result.subentries[0].state.kind | Should -Be 'symlink'
            $result.subentries[0].state.matches | Should -Be $true
        }
    }
}
