$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $root 'ConfigHelpers.ps1')
. (Join-Path $root 'ComfyUI.ps1')
. (Join-Path $root 'src\BatchQueue.ps1')

function Assert($Cond, [string]$Msg) {
    if (-not $Cond) { throw "Assertion failed: $Msg" }
}

$mockCode = @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Concurrent;

namespace ImageUpscaleKit.Tests
{
    public sealed class CountingMockComfyServer : IDisposable
    {
        private readonly HttpListener _listener = new HttpListener();
        private readonly CancellationTokenSource _cts = new CancellationTokenSource();
        private readonly ConcurrentDictionary<string, string> _histories = new ConcurrentDictionary<string, string>();
        private Task _loop;
        public int Port { get; private set; }
        public string BaseUrl { get { return "http://127.0.0.1:" + Port; } }
        public int SystemStatsCount { get; private set; }
        public int ObjectInfoCount { get; private set; }
        public int UploadCount { get; private set; }
        public int PromptCount { get; private set; }
        public byte[] OutputPngBytes { get; set; }

        public CountingMockComfyServer(byte[] pngBytes)
        {
            OutputPngBytes = pngBytes;
            var tcp = new TcpListener(IPAddress.Loopback, 0);
            tcp.Start();
            Port = ((IPEndPoint)tcp.LocalEndpoint).Port;
            tcp.Stop();
            _listener.Prefixes.Add("http://127.0.0.1:" + Port + "/");
            _listener.Start();
            _loop = Task.Run(AcceptLoop);
        }

        private async Task AcceptLoop()
        {
            while (!_cts.IsCancellationRequested)
            {
                HttpListenerContext ctx = null;
                try { ctx = await _listener.GetContextAsync(); }
                catch { if (_cts.IsCancellationRequested) break; continue; }
                _ = Task.Run(() => Handle(ctx));
            }
        }

        private async Task Handle(HttpListenerContext ctx)
        {
            try
            {
                string path = ctx.Request.Url.AbsolutePath;
                if (path == "/ws" && ctx.Request.IsWebSocketRequest)
                {
                    var wsCtx = await ctx.AcceptWebSocketAsync(null);
                    var buf = new byte[256];
                    while (wsCtx.WebSocket.State == System.Net.WebSockets.WebSocketState.Open && !_cts.IsCancellationRequested)
                    {
                        try
                        {
                            var r = await wsCtx.WebSocket.ReceiveAsync(new ArraySegment<byte>(buf), _cts.Token);
                            if (r.MessageType == System.Net.WebSockets.WebSocketMessageType.Close) break;
                        }
                        catch { break; }
                    }
                    return;
                }
                if (path == "/system_stats")
                {
                    SystemStatsCount++;
                    await WriteJson(ctx, 200, "{\"system\":{\"comfyui_version\":\"0.3.20\",\"pytorch_version\":\"2.7.0+xpu\",\"os\":\"nt\"},\"devices\":[{\"name\":\"xpu:0 Intel Arc\",\"type\":\"xpu\",\"vram_total\":12884901888,\"vram_free\":12000000000}]}");
                    return;
                }
                if (path == "/object_info")
                {
                    ObjectInfoCount++;
                    await WriteJson(ctx, 200, "{\"LoadImage\":{\"input\":{\"required\":{\"image\":[[\"example.png\"]]}}},\"SaveImage\":{\"input\":{\"required\":{\"filename_prefix\":[\"STRING\"]}}},\"UpscaleModelLoader\":{\"input\":{\"required\":{\"model_name\":[[\"m.pth\"]]}}},\"ImageUpscaleWithModel\":{\"input\":{\"required\":{\"upscale_model\":[\"UPSCALE_MODEL\"],\"image\":[\"IMAGE\"]}}}}");
                    return;
                }
                if (path == "/upload/image")
                {
                    using (var ms = new MemoryStream()) await ctx.Request.InputStream.CopyToAsync(ms);
                    UploadCount++;
                    await WriteJson(ctx, 200, "{\"name\":\"up_" + UploadCount + ".png\",\"subfolder\":\"\",\"type\":\"input\"}");
                    return;
                }
                if (path == "/prompt")
                {
                    using (var r = new StreamReader(ctx.Request.InputStream, Encoding.UTF8)) await r.ReadToEndAsync();
                    PromptCount++;
                    string pid = "p" + PromptCount;
                    _histories[pid] = "{\"" + pid + "\":{\"status\":{\"status_str\":\"success\",\"completed\":true},\"outputs\":{\"9\":{\"images\":[{\"filename\":\"out.png\",\"subfolder\":\"\",\"type\":\"output\"}]}}}}";
                    await WriteJson(ctx, 200, "{\"prompt_id\":\"" + pid + "\"}");
                    return;
                }
                if (path.StartsWith("/history/"))
                {
                    string pid = path.Substring("/history/".Length);
                    string json;
                    _histories.TryGetValue(pid, out json);
                    await WriteJson(ctx, 200, json ?? "{}");
                    return;
                }
                if (path == "/view")
                {
                    ctx.Response.StatusCode = 200;
                    ctx.Response.ContentType = "image/png";
                    ctx.Response.ContentLength64 = OutputPngBytes.Length;
                    await ctx.Response.OutputStream.WriteAsync(OutputPngBytes, 0, OutputPngBytes.Length);
                    ctx.Response.Close();
                    return;
                }
                await WriteJson(ctx, 404, "{}");
            }
            catch { try { ctx.Response.Close(); } catch { } }
        }

        private static async Task WriteJson(HttpListenerContext ctx, int status, string json)
        {
            byte[] data = Encoding.UTF8.GetBytes(json);
            ctx.Response.StatusCode = status;
            ctx.Response.ContentType = "application/json";
            ctx.Response.ContentLength64 = data.Length;
            await ctx.Response.OutputStream.WriteAsync(data, 0, data.Length);
            ctx.Response.Close();
        }

        public void Dispose()
        {
            _cts.Cancel();
            try { _listener.Stop(); _listener.Close(); } catch { }
        }
    }
}
'@

if (-not ('ImageUpscaleKit.Tests.CountingMockComfyServer' -as [type])) {
    Add-Type -TypeDefinition $mockCode -Language CSharp
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("iuk-batch-reuse-" + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($tmp)
try {
    # 1x1 valid PNG bytes
    $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
    $wfPath = Join-Path $tmp 'wf.json'
    $mapPath = Join-Path $tmp 'map.json'
    $outDir = Join-Path $tmp 'out'
    [void][IO.Directory]::CreateDirectory($outDir)

    @'
{
  "1": { "class_type": "LoadImage", "inputs": { "image": "example.png" } },
  "9": { "class_type": "SaveImage", "inputs": { "filename_prefix": "out", "images": ["1", 0] } }
}
'@ | Set-Content -LiteralPath $wfPath -Encoding UTF8

    @'
{
  "input_image": { "node": "1", "field": "image" },
  "output_node": "9"
}
'@ | Set-Content -LiteralPath $mapPath -Encoding UTF8

    $manifest = @()
    foreach ($i in 1..3) {
        $inFile = Join-Path $tmp "in_$i.png"
        $outFile = Join-Path $outDir "out_$i.png"
        [IO.File]::WriteAllBytes($inFile, $pngBytes)
        $manifest += @{ id = "item-$i"; input = $inFile; output = $outFile }
    }
    $manifestPath = Join-Path $tmp 'manifest.json'
    ($manifest | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    $server = [ImageUpscaleKit.Tests.CountingMockComfyServer]::new($pngBytes)
    try {
        $argsList = Build-IUKComfyBatchArguments -UpscaleScriptPath (Join-Path $root 'Upscale.ps1') -ManifestPath $manifestPath -Options @{
            ComfyEndpoint = $server.BaseUrl
            ComfyWorkflow = $wfPath
            ComfyWorkflowMap = $mapPath
        } -ContinueOnError
        Assert ($argsList -contains '-ComfyManifestPath') 'Expected -ComfyManifestPath argument'
        Assert ($argsList -contains '-ContinueOnError') 'Expected -ContinueOnError argument'

        $output = & pwsh -NoProfile -File (Join-Path $root 'Upscale.ps1') -Engine comfyui -ComfyManifestPath $manifestPath -ComfyEndpoint $server.BaseUrl -ComfyWorkflow $wfPath -ComfyWorkflowMap $mapPath -ContinueOnError 2>&1
        $exitCode = $LASTEXITCODE
        Assert ($exitCode -eq 0) "Upscale.ps1 manifest exited with $exitCode`: $($output -join "`n")"

        $text = $output -join "`n"
        foreach ($i in 1..3) {
            Assert ($text -match "\[IUK-ITEM-OK\] item-$i\|") "Missing [IUK-ITEM-OK] marker for item-$i"
            Assert (Test-Path -LiteralPath (Join-Path $outDir "out_$i.png") -PathType Leaf) "Missing output out_$i.png"
        }
        Assert ($server.SystemStatsCount -le 1) "Expected /system_stats <= 1, got $($server.SystemStatsCount)"
        Assert ($server.ObjectInfoCount -le 1) "Expected /object_info <= 1, got $($server.ObjectInfoCount)"
        Assert ($server.UploadCount -eq 3) "Expected 3 uploads, got $($server.UploadCount)"
        Assert ($server.PromptCount -eq 3) "Expected 3 prompts, got $($server.PromptCount)"

        Write-Host "PASS: ComfyUI batch reuse (stats=$($server.SystemStatsCount), object_info=$($server.ObjectInfoCount), uploads=$($server.UploadCount), prompts=$($server.PromptCount))." -ForegroundColor Green
    } finally {
        $server.Dispose()
    }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
