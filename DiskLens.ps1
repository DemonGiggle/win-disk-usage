param(
    [string]$Path,
    [switch]$Demo,
    [string]$ScreenshotPath
)

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$scannerSource = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

public sealed class DiskLensNode
{
    public string Name { get; set; }
    public string Path { get; set; }
    public long Size { get; set; }
    public long Files { get; set; }
    public long Folders { get; set; }
    public long Errors { get; set; }
    public List<DiskLensNode> Children { get; set; }
}

internal sealed class DiskLensDirectoryRecord
{
    public readonly string Path;
    public readonly ConcurrentBag<string> Children = new ConcurrentBag<string>();
    public long LocalSize;
    public long LocalFiles;
    public long LocalErrors;

    public DiskLensDirectoryRecord(string path)
    {
        Path = path;
    }
}

public static class DiskLensScanner
{
    public static long ProcessedFolders;
    public static int LastWorkerCount;
    private static volatile bool CancelRequested;

    public static void Cancel()
    {
        CancelRequested = true;
    }

    public static DiskLensNode Scan(string rootPath, int requestedWorkers)
    {
        ProcessedFolders = 0;
        CancelRequested = false;
        int workerCount = Math.Max(1, Math.Min(8, requestedWorkers));
        LastWorkerCount = workerCount;

        var queue = new ConcurrentQueue<string>();
        var records = new ConcurrentDictionary<string, DiskLensDirectoryRecord>(
            StringComparer.OrdinalIgnoreCase);
        long pending = 1;
        queue.Enqueue(rootPath);
        records.TryAdd(rootPath, new DiskLensDirectoryRecord(rootPath));

        var workers = new Task[workerCount];
        for (int workerIndex = 0; workerIndex < workerCount; workerIndex++)
        {
            workers[workerIndex] = Task.Factory.StartNew(() =>
            {
                while (true)
                {
                    if (CancelRequested) break;
                    string folderPath;
                    if (!queue.TryDequeue(out folderPath))
                    {
                        if (Interlocked.Read(ref pending) == 0) break;
                        Thread.Sleep(2);
                        continue;
                    }

                    DiskLensDirectoryRecord record;
                    if (!records.TryGetValue(folderPath, out record))
                    {
                        Interlocked.Decrement(ref pending);
                        continue;
                    }

                    try
                    {
                        foreach (string entry in Directory.EnumerateFileSystemEntries(folderPath))
                        {
                            if (CancelRequested) break;
                            try
                            {
                                FileAttributes attributes = File.GetAttributes(entry);
                                if ((attributes & FileAttributes.ReparsePoint) != 0) continue;

                                if ((attributes & FileAttributes.Directory) != 0)
                                {
                                    var child = new DiskLensDirectoryRecord(entry);
                                    if (records.TryAdd(entry, child))
                                    {
                                        record.Children.Add(entry);
                                        Interlocked.Increment(ref pending);
                                        queue.Enqueue(entry);
                                    }
                                }
                                else
                                {
                                    record.LocalSize += new FileInfo(entry).Length;
                                    record.LocalFiles++;
                                }
                            }
                            catch
                            {
                                record.LocalErrors++;
                            }
                        }
                    }
                    catch
                    {
                        record.LocalErrors++;
                    }
                    finally
                    {
                        Interlocked.Increment(ref ProcessedFolders);
                        Interlocked.Decrement(ref pending);
                    }
                }
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }

        Task.WaitAll(workers);
        return BuildNode(rootPath, records);
    }

    private static DiskLensNode BuildNode(
        string folderPath,
        ConcurrentDictionary<string, DiskLensDirectoryRecord> records)
    {
        DiskLensDirectoryRecord record;
        records.TryGetValue(folderPath, out record);
        var node = new DiskLensNode
        {
            Path = folderPath,
            Name = GetDisplayName(folderPath),
            Size = record == null ? 0 : record.LocalSize,
            Files = record == null ? 0 : record.LocalFiles,
            Folders = 0,
            Errors = record == null ? 1 : record.LocalErrors,
            Children = new List<DiskLensNode>()
        };

        if (record != null)
        {
            foreach (string childPath in record.Children)
            {
                DiskLensNode child = BuildNode(childPath, records);
                node.Children.Add(child);
                node.Size += child.Size;
                node.Files += child.Files;
                node.Folders += child.Folders + 1;
                node.Errors += child.Errors;
            }
        }
        return node;
    }

    private static string GetDisplayName(string folderPath)
    {
        string trimmed = folderPath.TrimEnd(
            Path.DirectorySeparatorChar,
            Path.AltDirectorySeparatorChar);
        string name = Path.GetFileName(trimmed);
        return String.IsNullOrWhiteSpace(name) ? folderPath : name;
    }
}
'@
if ($null -eq ('DiskLensScanner' -as [type])) {
    Add-Type -TypeDefinition $scannerSource -Language CSharp
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DiskLens" Width="1380" Height="860" MinWidth="1060" MinHeight="680"
        WindowStartupLocation="CenterScreen" Background="{DynamicResource AppBackground}"
        FontFamily="Segoe UI" Foreground="{DynamicResource PrimaryText}">
    <Window.Resources>
        <SolidColorBrush x:Key="AppBackground" Color="#0B0F17"/>
        <SolidColorBrush x:Key="Panel" Color="#121824"/>
        <SolidColorBrush x:Key="Panel2" Color="#171E2C"/>
        <SolidColorBrush x:Key="Muted" Color="#8B96A9"/>
        <SolidColorBrush x:Key="Accent" Color="#7C6CF2"/>
        <SolidColorBrush x:Key="PrimaryText" Color="#E8ECF4"/>
        <SolidColorBrush x:Key="SecondaryText" Color="#AAB3C2"/>
        <SolidColorBrush x:Key="ControlBackground" Color="#20283A"/>
        <SolidColorBrush x:Key="ControlBorder" Color="#2B3549"/>
        <SolidColorBrush x:Key="TrackBackground" Color="#252E40"/>
        <SolidColorBrush x:Key="MapBackground" Color="#0E1420"/>
        <Style TargetType="Button">
            <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
            <Setter Property="Background" Value="{DynamicResource ControlBackground}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,8"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" CornerRadius="7" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ComboBox">
            <Setter Property="Background" Value="{DynamicResource Panel2}"/>
            <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource ControlBorder}"/>
            <Setter Property="Padding" Value="10,7"/>
        </Style>
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="8"/>
            <Setter Property="Background" Value="Transparent"/>
        </Style>
    </Window.Resources>

    <Grid Margin="26,20,26,22">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="0,0,0,18">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel>
                <TextBlock FontSize="26" FontWeight="SemiBold" Text="DiskLens"/>
                <TextBlock Foreground="{StaticResource Muted}" Margin="0,4,0,0"
                           Text="See what is taking up space, then drill all the way down."/>
            </StackPanel>
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <ComboBox x:Name="DrivePicker" Width="190" Margin="0,0,10,0"/>
                <Button x:Name="ThemeButton" Content="Light theme" Margin="0,0,10,0"/>
                <Button x:Name="BrowseButton" Content="Choose folder" Margin="0,0,10,0"/>
                <Button x:Name="ScanButton" Content="Scan now" Background="{StaticResource Accent}" FontWeight="SemiBold"/>
            </StackPanel>
        </Grid>

        <Grid Grid.Row="1" Margin="0,0,0,18">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border Background="{StaticResource Panel}" CornerRadius="10" Padding="18,14" Margin="0,0,10,0">
                <StackPanel>
                    <TextBlock Foreground="{StaticResource Muted}" Text="SCANNED SIZE" FontSize="11" FontWeight="SemiBold"/>
                    <TextBlock x:Name="TotalSizeText" Text="-" FontSize="22" FontWeight="SemiBold" Margin="0,5,0,0"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="1" Background="{StaticResource Panel}" CornerRadius="10" Padding="18,14" Margin="0,0,10,0">
                <StackPanel>
                    <TextBlock Foreground="{StaticResource Muted}" Text="FILES" FontSize="11" FontWeight="SemiBold"/>
                    <TextBlock x:Name="FileCountText" Text="-" FontSize="22" FontWeight="SemiBold" Margin="0,5,0,0"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="2" Background="{StaticResource Panel}" CornerRadius="10" Padding="18,14" Margin="0,0,10,0">
                <StackPanel>
                    <TextBlock Foreground="{StaticResource Muted}" Text="FOLDERS" FontSize="11" FontWeight="SemiBold"/>
                    <TextBlock x:Name="FolderCountText" Text="-" FontSize="22" FontWeight="SemiBold" Margin="0,5,0,0"/>
                </StackPanel>
            </Border>
            <Border Grid.Column="3" Background="{StaticResource Panel}" CornerRadius="10" Padding="18,14">
                <StackPanel>
                    <TextBlock Foreground="{StaticResource Muted}" Text="UNREADABLE" FontSize="11" FontWeight="SemiBold"/>
                    <TextBlock x:Name="ErrorCountText" Text="-" FontSize="22" FontWeight="SemiBold" Margin="0,5,0,0"/>
                </StackPanel>
            </Border>
        </Grid>

        <Border Grid.Row="2" Background="{StaticResource Panel}" CornerRadius="9" Padding="12,8" Margin="0,0,0,14">
            <ScrollViewer HorizontalScrollBarVisibility="Auto" VerticalScrollBarVisibility="Disabled">
                <StackPanel x:Name="Breadcrumbs" Orientation="Horizontal"/>
            </ScrollViewer>
        </Border>

        <Grid Grid.Row="3">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="0.38*"/>
                <ColumnDefinition Width="14"/>
                <ColumnDefinition Width="0.62*"/>
            </Grid.ColumnDefinitions>

            <Border Grid.Column="0" Background="{StaticResource Panel}" CornerRadius="11" Padding="16">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Margin="2,0,2,12">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Folders" FontSize="16" FontWeight="SemiBold"/>
                        <TextBlock Grid.Column="1" Text="largest first" Foreground="{StaticResource Muted}" FontSize="12"/>
                    </Grid>
                    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                        <StackPanel x:Name="FolderList"/>
                    </ScrollViewer>
                </Grid>
            </Border>

            <Border Grid.Column="2" Background="{StaticResource Panel}" CornerRadius="11" Padding="16">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Margin="2,0,2,12">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Treemap" FontSize="16" FontWeight="SemiBold"/>
                        <TextBlock x:Name="TreemapHint" Grid.Column="1" Text="tile area = folder size"
                                   Foreground="{StaticResource Muted}" FontSize="12"/>
                    </Grid>
                    <Grid Grid.Row="1" x:Name="TreemapHost" ClipToBounds="True">
                        <Canvas x:Name="TreemapCanvas" Background="{DynamicResource MapBackground}"/>
                        <StackPanel x:Name="EmptyState" HorizontalAlignment="Center" VerticalAlignment="Center">
                            <TextBlock Text="[]" FontSize="38" HorizontalAlignment="Center" Foreground="#566078"/>
                            <TextBlock Text="Choose a drive or folder to begin" FontSize="16" Margin="0,10,0,0"/>
                            <TextBlock Text="The scan runs in the background." Foreground="{StaticResource Muted}"
                                       HorizontalAlignment="Center" Margin="0,5,0,0"/>
                        </StackPanel>
                    </Grid>
                </Grid>
            </Border>
        </Grid>

        <Grid Grid.Row="4" Margin="0,15,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Orientation="Horizontal">
                <Ellipse x:Name="StatusDot" Width="8" Height="8" Fill="#566078" Margin="0,0,8,0"/>
                <TextBlock x:Name="StatusText" Text="Ready" Foreground="{StaticResource Muted}"/>
            </StackPanel>
                <TextBlock Grid.Column="1" Text="Click a folder to drill down  |  hover a tile for details"
                       Foreground="{StaticResource Muted}" FontSize="12"/>
        </Grid>
    </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$names = @(
    'DrivePicker','ThemeButton','BrowseButton','ScanButton','TotalSizeText','FileCountText',
    'FolderCountText','ErrorCountText','Breadcrumbs','FolderList','TreemapHost',
    'TreemapCanvas','EmptyState','StatusDot','StatusText','TreemapHint'
)
foreach ($name in $names) { Set-Variable -Name $name -Value $window.FindName($name) }

$script:RootNode = $null
$script:CurrentNode = $null
$script:NodeIndex = @{}
$script:ParentIndex = @{}
$script:ScanPowerShell = $null
$script:ScanHandle = $null
$script:ScanStarted = $null
$script:SelectedPath = $null
$script:Theme = 'Dark'
$script:WorkerCount = 1
$script:Palette = @('#6C5CE7','#4F7DF3','#27A9E1','#19A989','#E1A33C','#E46D61','#A76BE8','#D85A8A')

function Format-Size([double]$bytes) {
    if ($bytes -ge 1TB) { return '{0:N2} TB' -f ($bytes / 1TB) }
    if ($bytes -ge 1GB) { return '{0:N2} GB' -f ($bytes / 1GB) }
    if ($bytes -ge 1MB) { return '{0:N1} MB' -f ($bytes / 1MB) }
    if ($bytes -ge 1KB) { return '{0:N1} KB' -f ($bytes / 1KB) }
    return '{0:N0} B' -f $bytes
}

function New-Brush([string]$color) {
    return [Windows.Media.BrushConverter]::new().ConvertFromString($color)
}

function Set-ResourceColor([string]$key, [string]$color) {
    $brush = $window.Resources[$key]
    if ($brush -is [Windows.Media.SolidColorBrush]) {
        if ($brush.IsFrozen) {
            $window.Resources[$key] = New-Brush $color
        } else {
            $brush.Color = [Windows.Media.ColorConverter]::ConvertFromString($color)
        }
    }
}

function Set-Theme([string]$theme) {
    $script:Theme = $theme
    if ($theme -eq 'Light') {
        Set-ResourceColor 'AppBackground' '#F2F5FA'
        Set-ResourceColor 'Panel' '#FFFFFF'
        Set-ResourceColor 'Panel2' '#F7F9FC'
        Set-ResourceColor 'Muted' '#697386'
        Set-ResourceColor 'PrimaryText' '#182033'
        Set-ResourceColor 'SecondaryText' '#596579'
        Set-ResourceColor 'ControlBackground' '#E8EDF5'
        Set-ResourceColor 'ControlBorder' '#D4DBE7'
        Set-ResourceColor 'TrackBackground' '#E5EAF2'
        Set-ResourceColor 'MapBackground' '#E9EEF6'
        $ThemeButton.Content = 'Dark theme'
    } else {
        Set-ResourceColor 'AppBackground' '#0B0F17'
        Set-ResourceColor 'Panel' '#121824'
        Set-ResourceColor 'Panel2' '#171E2C'
        Set-ResourceColor 'Muted' '#8B96A9'
        Set-ResourceColor 'PrimaryText' '#E8ECF4'
        Set-ResourceColor 'SecondaryText' '#AAB3C2'
        Set-ResourceColor 'ControlBackground' '#20283A'
        Set-ResourceColor 'ControlBorder' '#2B3549'
        Set-ResourceColor 'TrackBackground' '#252E40'
        Set-ResourceColor 'MapBackground' '#0E1420'
        $ThemeButton.Content = 'Light theme'
    }
    if ($null -ne $script:CurrentNode) { Show-Node $script:CurrentNode }
}

function Find-Node([object]$node, [string]$target) {
    if ($script:NodeIndex.ContainsKey($target)) { return $script:NodeIndex[$target] }
    return $null
}

function Build-NodeIndex([object]$node) {
    $stack = New-Object System.Collections.Stack
    $stack.Push(@($node, $null))
    while ($stack.Count -gt 0) {
        $pair = $stack.Pop()
        $current = $pair[0]
        $parent = $pair[1]
        $currentPath = [string]$current.Path
        $script:NodeIndex[$currentPath] = $current
        if ($null -ne $parent) { $script:ParentIndex[$currentPath] = [string]$parent.Path }
        foreach ($child in @($current.Children)) { $stack.Push(@($child, $current)) }
    }
}

function Add-Breadcrumb([object]$node, [bool]$isLast) {
    $button = New-Object Windows.Controls.Button
    $button.Content = if ($isLast) { $node.Name } else { "$($node.Name)  >" }
    $button.Tag = $node.Path
    $button.Background = [Windows.Media.Brushes]::Transparent
    $button.Foreground = if ($isLast) { $window.Resources['PrimaryText'] } else { $window.Resources['Muted'] }
    $button.Padding = '7,3'
    $button.Add_Click({
        $target = Find-Node $script:RootNode ([string]$this.Tag)
        if ($null -ne $target) { Show-Node $target }
    })
    [void]$Breadcrumbs.Children.Add($button)
}

function Get-NodeChain([object]$target) {
    $chain = New-Object System.Collections.ArrayList
    $cursor = [string]$target.Path
    while (-not [string]::IsNullOrWhiteSpace($cursor)) {
        $chain.Insert(0, $script:NodeIndex[$cursor])
        if (-not $script:ParentIndex.ContainsKey($cursor)) { break }
        $cursor = $script:ParentIndex[$cursor]
    }
    return @($chain.ToArray())
}

function Add-FolderRow([object]$child, [double]$parentSize, [int]$index) {
    $button = New-Object Windows.Controls.Button
    $button.Tag = $child.Path
    $button.Background = [Windows.Media.Brushes]::Transparent
    $button.Padding = '8,9'
    $button.Margin = '0,0,0,3'
    $button.HorizontalContentAlignment = 'Stretch'

    $grid = New-Object Windows.Controls.Grid
    $grid.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width='*' }))
    $grid.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width='Auto' }))
    $grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition -Property @{ Height='Auto' }))
    $grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition -Property @{ Height='6' }))

    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $child.Name
    $name.FontWeight = 'Medium'
    $name.TextTrimming = 'CharacterEllipsis'
    $name.Margin = '0,0,12,7'
    [Windows.Controls.Grid]::SetColumn($name, 0)

    $size = New-Object Windows.Controls.TextBlock
    $percent = if ($parentSize -gt 0) { ($child.Size / $parentSize) * 100 } else { 0 }
    $size.Text = "$(Format-Size $child.Size)  |  $([Math]::Round($percent,1))%"
    $size.Foreground = $window.Resources['SecondaryText']
    $size.FontSize = 12
    [Windows.Controls.Grid]::SetColumn($size, 1)

    $track = New-Object Windows.Controls.Border
    $track.Background = $window.Resources['TrackBackground']
    $track.CornerRadius = 3
    [Windows.Controls.Grid]::SetRow($track, 1)
    [Windows.Controls.Grid]::SetColumnSpan($track, 2)
    $bar = New-Object Windows.Controls.Border
    $bar.Background = New-Brush $script:Palette[$index % $script:Palette.Count]
    $bar.CornerRadius = 3
    $bar.HorizontalAlignment = 'Left'
    $bar.Width = [Math]::Max(2, [Math]::Min(310, 310 * $percent / 100))
    $track.Child = $bar

    [void]$grid.Children.Add($name)
    [void]$grid.Children.Add($size)
    [void]$grid.Children.Add($track)
    $button.Content = $grid
    $button.ToolTip = $child.Path
    $button.Add_Click({
        $target = Find-Node $script:RootNode ([string]$this.Tag)
        if ($null -ne $target) { Show-Node $target }
    })
    [void]$FolderList.Children.Add($button)
}

function Add-MapTile([object]$node, [double]$x, [double]$y, [double]$width, [double]$height, [int]$index) {
    if ($width -lt 2 -or $height -lt 2) { return }
    $button = New-Object Windows.Controls.Button
    $button.Tag = $node.Path
    $button.Width = [Math]::Max(1, $width - 3)
    $button.Height = [Math]::Max(1, $height - 3)
    $button.Padding = '8,6'
    $button.HorizontalContentAlignment = 'Left'
    $button.VerticalContentAlignment = 'Top'
    $button.Background = New-Brush $script:Palette[$index % $script:Palette.Count]
    $button.Opacity = 0.9
    $button.ToolTip = "$($node.Path)`n$(Format-Size $node.Size) | $($node.Files.ToString('N0')) files"
    [Windows.Controls.Canvas]::SetLeft($button, $x + 1)
    [Windows.Controls.Canvas]::SetTop($button, $y + 1)

    if ($width -gt 88 -and $height -gt 44) {
        $stack = New-Object Windows.Controls.StackPanel
        $label = New-Object Windows.Controls.TextBlock
        $label.Text = $node.Name
        $label.FontWeight = 'SemiBold'
        $label.FontSize = if ($width -gt 170 -and $height -gt 80) { 14 } else { 12 }
        $label.TextTrimming = 'CharacterEllipsis'
        $label.Foreground = [Windows.Media.Brushes]::White
        [void]$stack.Children.Add($label)
        if ($height -gt 68) {
            $size = New-Object Windows.Controls.TextBlock
            $size.Text = Format-Size $node.Size
            $size.Margin = '0,4,0,0'
            $size.FontSize = 11
            $size.Foreground = New-Brush '#E9E7FF'
            [void]$stack.Children.Add($size)
        }
        $button.Content = $stack
    }
    $button.Add_Click({
        $target = Find-Node $script:RootNode ([string]$this.Tag)
        if ($null -ne $target) { Show-Node $target }
    })
    [void]$TreemapCanvas.Children.Add($button)
}

function Draw-Partition([object[]]$items, [double]$x, [double]$y, [double]$width, [double]$height, [int]$offset) {
    if ($items.Count -eq 0) { return }
    if ($items.Count -eq 1) {
        Add-MapTile $items[0] $x $y $width $height $offset
        return
    }
    $total = [double](($items | Measure-Object -Property Size -Sum).Sum)
    if ($total -le 0) { return }
    $half = $total / 2
    $sum = 0.0
    $split = 1
    for ($i = 0; $i -lt $items.Count - 1; $i++) {
        $sum += [double]$items[$i].Size
        $split = $i + 1
        if ($sum -ge $half) { break }
    }
    $first = @($items[0..($split - 1)])
    $second = @($items[$split..($items.Count - 1)])
    $ratio = [Math]::Max(0.02, [Math]::Min(0.98, $sum / $total))
    if ($width -ge $height) {
        $w1 = $width * $ratio
        Draw-Partition $first $x $y $w1 $height $offset
        Draw-Partition $second ($x + $w1) $y ($width - $w1) $height ($offset + $first.Count)
    } else {
        $h1 = $height * $ratio
        Draw-Partition $first $x $y $width $h1 $offset
        Draw-Partition $second $x ($y + $h1) $width ($height - $h1) ($offset + $first.Count)
    }
}

function Render-Treemap {
    $TreemapCanvas.Children.Clear()
    if ($null -eq $script:CurrentNode) { return }
    $children = @($script:CurrentNode.Children | Where-Object { $_.Size -gt 0 } | Sort-Object Size -Descending | Select-Object -First 80)
    if ($children.Count -eq 0) {
        $empty = New-Object Windows.Controls.TextBlock
        $empty.Text = 'No subfolders with measurable content'
        $empty.Foreground = $window.Resources['Muted']
        $empty.FontSize = 14
        [Windows.Controls.Canvas]::SetLeft($empty, 28)
        [Windows.Controls.Canvas]::SetTop($empty, 28)
        [void]$TreemapCanvas.Children.Add($empty)
        return
    }
    $width = [Math]::Max(100, $TreemapHost.ActualWidth)
    $height = [Math]::Max(100, $TreemapHost.ActualHeight)
    $TreemapCanvas.Width = $width
    $TreemapCanvas.Height = $height
    Draw-Partition $children 0 0 $width $height 0
}

function Show-Node([object]$node) {
    $script:CurrentNode = $node
    $FolderList.Children.Clear()
    $Breadcrumbs.Children.Clear()
    $children = @($node.Children | Sort-Object Size -Descending)
    $chain = @(Get-NodeChain $node)
    for ($i = 0; $i -lt $chain.Count; $i++) { Add-Breadcrumb $chain[$i] ($i -eq $chain.Count - 1) }
    for ($i = 0; $i -lt $children.Count; $i++) { Add-FolderRow $children[$i] $node.Size $i }
    $TreemapHint.Text = "$(Format-Size $node.Size) | $($children.Count) direct folders"
    Render-Treemap
}

function Set-Status([string]$text, [string]$color) {
    $StatusText.Text = $text
    $StatusDot.Fill = New-Brush $color
}

function New-DemoNode(
    [string]$name,
    [string]$parentPath,
    [double]$sizeGB,
    [int64]$files,
    [int64]$folders,
    [object[]]$children = @()
) {
    $nodePath = if ([string]::IsNullOrWhiteSpace($parentPath)) { $name } else { "$parentPath\$name" }
    return [pscustomobject]@{
        Name = $name
        Path = $nodePath
        Size = [int64]($sizeGB * 1GB)
        Files = $files
        Folders = $folders
        Errors = 0
        Children = @($children)
    }
}

function New-DemoData {
    $mediaPath = 'Sample Drive\Media'
    $developmentPath = 'Sample Drive\Development'
    $applicationsPath = 'Sample Drive\Applications'
    $documentsPath = 'Sample Drive\Documents'

    $media = New-DemoNode 'Media' 'Sample Drive' 268.4 42850 326 @(
        (New-DemoNode 'Photos' $mediaPath 118.6 28740 184),
        (New-DemoNode 'Video' $mediaPath 96.2 436 24),
        (New-DemoNode 'Music' $mediaPath 53.6 13674 118)
    )
    $development = New-DemoNode 'Development' 'Sample Drive' 211.8 118420 1983 @(
        (New-DemoNode 'Repositories' $developmentPath 96.5 86420 1650),
        (New-DemoNode 'Build cache' $developmentPath 68.3 24870 204),
        (New-DemoNode 'SDKs' $developmentPath 47.0 7130 129)
    )
    $applications = New-DemoNode 'Applications' 'Sample Drive' 156.7 36240 890 @(
        (New-DemoNode 'Creative tools' $applicationsPath 72.4 12680 284),
        (New-DemoNode 'Productivity' $applicationsPath 48.1 14720 356),
        (New-DemoNode 'Utilities' $applicationsPath 36.2 8840 250)
    )
    $documents = New-DemoNode 'Documents' 'Sample Drive' 56.4 18460 442 @(
        (New-DemoNode 'Projects' $documentsPath 28.6 8240 185),
        (New-DemoNode 'Archive' $documentsPath 17.9 4860 116),
        (New-DemoNode 'Reports' $documentsPath 9.9 5360 141)
    )
    return New-DemoNode 'Sample Drive' '' 864.0 238680 4782 @(
        $media,
        $development,
        $applications,
        (New-DemoNode 'Games' 'Sample Drive' 122.0 18420 518),
        $documents,
        (New-DemoNode 'System data' 'Sample Drive' 48.7 4240 623)
    )
}

function Show-DemoData {
    $DrivePicker.Visibility = 'Collapsed'
    $script:RootNode = New-DemoData
    $script:NodeIndex = @{}
    $script:ParentIndex = @{}
    Build-NodeIndex $script:RootNode
    $TotalSizeText.Text = Format-Size $script:RootNode.Size
    $FileCountText.Text = $script:RootNode.Files.ToString('N0')
    $FolderCountText.Text = $script:RootNode.Folders.ToString('N0')
    $ErrorCountText.Text = '0'
    $EmptyState.Visibility = 'Collapsed'
    Show-Node $script:RootNode
    Set-Status 'Demo data | no disk was scanned' '#19A989'
}

function Save-WindowScreenshot([string]$targetPath) {
    $absolutePath = [System.IO.Path]::GetFullPath($targetPath)
    $directory = [System.IO.Path]::GetDirectoryName($absolutePath)
    if (-not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $window.UpdateLayout()
    $width = [Math]::Max(1, [int]$window.ActualWidth)
    $height = [Math]::Max(1, [int]$window.ActualHeight)
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap(
        $width, $height, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window)
    $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [System.IO.File]::Create($absolutePath)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

function Start-Scan([string]$scanPath) {
    if ([string]::IsNullOrWhiteSpace($scanPath) -or -not (Test-Path -LiteralPath $scanPath)) { return }
    if ($null -ne $script:ScanPowerShell) { return }
    $script:SelectedPath = $scanPath
    $script:WorkerCount = [Math]::Max(1, [Math]::Min(4, [Environment]::ProcessorCount))
    if ($scanPath.StartsWith('\\')) { $script:WorkerCount = [Math]::Min(2, $script:WorkerCount) }
    $ScanButton.IsEnabled = $false
    $BrowseButton.IsEnabled = $false
    $DrivePicker.IsEnabled = $false
    $EmptyState.Visibility = 'Visible'
    $EmptyState.Children[1].Text = 'Scanning...'
    $EmptyState.Children[2].Text = $scanPath
    Set-Status "Scanning $scanPath with $script:WorkerCount workers" '#E1A33C'
    $script:ScanStarted = Get-Date

    $worker = @'
param($RootPath, $Workers)
[DiskLensScanner]::Scan($RootPath, $Workers)
'@
    $script:ScanPowerShell = [PowerShell]::Create()
    [void]$script:ScanPowerShell.AddScript($worker).AddArgument($scanPath).AddArgument($script:WorkerCount)
    $script:ScanHandle = $script:ScanPowerShell.BeginInvoke()
}

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(300)
$timer.Add_Tick({
    if ($null -eq $script:ScanPowerShell) { return }
    $elapsed = [int]((Get-Date) - $script:ScanStarted).TotalSeconds
    $processed = [DiskLensScanner]::ProcessedFolders
    $StatusText.Text = "Scanning with $script:WorkerCount workers | $($processed.ToString('N0')) folders | ${elapsed}s"
    if (-not $script:ScanHandle.IsCompleted) { return }
    try {
        $result = $script:ScanPowerShell.EndInvoke($script:ScanHandle)
        if ($result.Count -eq 0) { throw 'The scan returned no data.' }
        $script:RootNode = $result[0]
        $script:NodeIndex = @{}
        $script:ParentIndex = @{}
        Build-NodeIndex $script:RootNode
        $TotalSizeText.Text = Format-Size $script:RootNode.Size
        $FileCountText.Text = $script:RootNode.Files.ToString('N0')
        $FolderCountText.Text = $script:RootNode.Folders.ToString('N0')
        $ErrorCountText.Text = $script:RootNode.Errors.ToString('N0')
        $EmptyState.Visibility = 'Collapsed'
        Show-Node $script:RootNode
        Set-Status "Scan finished in ${elapsed}s" '#19A989'
    } catch {
        $EmptyState.Children[1].Text = 'Scan could not be completed'
        $EmptyState.Children[2].Text = $_.Exception.Message
        Set-Status 'Scan failed' '#E46D61'
    } finally {
        $script:ScanPowerShell.Dispose()
        $script:ScanPowerShell = $null
        $script:ScanHandle = $null
        $ScanButton.IsEnabled = $true
        $BrowseButton.IsEnabled = $true
        $DrivePicker.IsEnabled = $true
    }
})
$timer.Start()

foreach ($drive in [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) {
    $free = Format-Size $drive.AvailableFreeSpace
    $item = New-Object Windows.Controls.ComboBoxItem
    $item.Content = "$($drive.Name)  |  $free free"
    $item.Tag = $drive.RootDirectory.FullName
    [void]$DrivePicker.Items.Add($item)
}
if ($DrivePicker.Items.Count -gt 0) { $DrivePicker.SelectedIndex = 0 }

$BrowseButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Choose a folder to analyze'
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        Start-Scan $dialog.SelectedPath
    }
})
$ThemeButton.Add_Click({
    if ($script:Theme -eq 'Dark') { Set-Theme 'Light' } else { Set-Theme 'Dark' }
})
$ScanButton.Add_Click({
    if ($null -ne $DrivePicker.SelectedItem) {
        Start-Scan ([string]$DrivePicker.SelectedItem.Tag)
    }
})
$TreemapHost.Add_SizeChanged({
    if ($null -ne $script:CurrentNode) { Render-Treemap }
})
$window.Add_Closing({
    $timer.Stop()
    if ($null -ne $script:ScanPowerShell) {
        [DiskLensScanner]::Cancel()
        $script:ScanPowerShell.Stop()
        $script:ScanPowerShell.Dispose()
    }
})

if ($Demo) {
    $window.Add_ContentRendered({
        Show-DemoData
        if (-not [string]::IsNullOrWhiteSpace($ScreenshotPath)) {
            [void]$window.Dispatcher.BeginInvoke(
                [Action]{
                    Save-WindowScreenshot $ScreenshotPath
                    $window.Close()
                },
                [Windows.Threading.DispatcherPriority]::ApplicationIdle)
        }
    })
} elseif (-not [string]::IsNullOrWhiteSpace($Path)) {
    $window.Add_ContentRendered({ Start-Scan $Path })
}
[void]$window.ShowDialog()
