using System;
using System.Collections;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Threading;

namespace ImageUpscaleKit.Execution
{
    public sealed class IukAsyncProcessRunner : IDisposable
    {
        private const int OutputDrainTimeoutMs = 3000;
        private const int DisposeWaitMs = 2000;
        private readonly object _gate = new object();
        private readonly Process _process;
        private readonly ConcurrentQueue<string> _lines = new ConcurrentQueue<string>();
        private readonly Stopwatch _elapsed = new Stopwatch();
        private readonly Stopwatch _outputDrain = new Stopwatch();
        private int _openStreams = 2;
        private int _exitCode = -1;
        private bool _wasKilled;
        private bool _completed;
        private bool _disposed;

        public bool WasKilled { get { lock (_gate) return _wasKilled; } }
        public int ProcessId { get; }

        public IukAsyncProcessRunner(string fileName, IEnumerable arguments, string workingDirectory = null)
        {
            if (string.IsNullOrWhiteSpace(fileName))
                throw new ArgumentException("Executable path is required.", nameof(fileName));
            if (arguments is string)
                throw new ArgumentException("Supply individual arguments, not a command line string.", nameof(arguments));

            var psi = new ProcessStartInfo
            {
                FileName = fileName,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            if (!string.IsNullOrWhiteSpace(workingDirectory))
                psi.WorkingDirectory = workingDirectory;

            if (arguments != null)
            {
                foreach (var arg in arguments)
                {
                    if (arg != null)
                        psi.ArgumentList.Add(arg.ToString());
                }
            }

            _process = new Process { StartInfo = psi };
            _process.OutputDataReceived += OnOutput;
            _process.ErrorDataReceived += OnError;
            bool started = false;
            try
            {
                _elapsed.Start();
                started = _process.Start();
                if (!started)
                    throw new InvalidOperationException("Failed to start process: " + fileName);

                ProcessId = _process.Id;
                _process.BeginOutputReadLine();
                _process.BeginErrorReadLine();
            }
            catch
            {
                try
                {
                    if (started && TryKillTree())
                        _process.WaitForExit(DisposeWaitMs);
                }
                finally
                {
                    CloseProcess();
                }
                throw;
            }
        }

        private void OnOutput(object sender, DataReceivedEventArgs e)
        {
            if (e.Data == null)
                Interlocked.Decrement(ref _openStreams);
            else
                _lines.Enqueue(e.Data);
        }

        private void OnError(object sender, DataReceivedEventArgs e)
        {
            if (e.Data == null)
                Interlocked.Decrement(ref _openStreams);
            else
                _lines.Enqueue("[ERR] " + e.Data);
        }

        public bool HasExited
        {
            get { lock (_gate) return PollCompletion(); }
        }

        public int ExitCode
        {
            get { lock (_gate) return PollCompletion() ? _exitCode : -1; }
        }

        public long ElapsedMilliseconds
        {
            get { lock (_gate) return _elapsed.ElapsedMilliseconds; }
        }

        private bool PollCompletion()
        {
            if (_completed || _disposed)
                return true;
            if (!_process.HasExited)
                return false;

            if (!_outputDrain.IsRunning)
            {
                _elapsed.Stop();
                _exitCode = _process.ExitCode;
                _outputDrain.Start();
            }

            if (Volatile.Read(ref _openStreams) == 0)
            {
                // Both EOF callbacks have arrived. Complete the async readers before the final drain.
                _process.WaitForExit();
            }
            else if (_outputDrain.ElapsedMilliseconds < OutputDrainTimeoutMs)
            {
                return false;
            }
            else
            {
                // A surviving descendant can still own an inherited pipe after the root exits.
                _lines.Enqueue("[WARN] Timed out draining process output after exit; output may be incomplete.");
            }

            CloseProcess();
            _completed = true;
            return true;
        }

        public string[] DrainOutput()
        {
            var list = new List<string>();
            // A producer can continue writing while the UI polls, so drain only this snapshot.
            for (int remaining = _lines.Count; remaining > 0 && _lines.TryDequeue(out string line); remaining--)
                list.Add(line);
            return list.ToArray();
        }

        public void KillTree()
        {
            lock (_gate)
            {
                if (!_disposed && !_completed && !_wasKilled)
                    _wasKilled = TryKillTree();
            }
        }

        private bool TryKillTree()
        {
            if (_process.HasExited)
                return false;

            try
            {
                _process.Kill(entireProcessTree: true);
                return true;
            }
            catch (InvalidOperationException) when (_process.HasExited)
            {
                return false;
            }
            catch (Exception ex) when (ex is NotSupportedException || ex is Win32Exception || ex is AggregateException)
            {
                _lines.Enqueue("[WARN] Could not terminate the entire process tree: " + ex.Message);
                try
                {
                    if (!_process.HasExited)
                        _process.Kill();
                    return true;
                }
                catch (InvalidOperationException) when (_process.HasExited)
                {
                    return true;
                }
                catch (Win32Exception fallbackError)
                {
                    _lines.Enqueue("[ERR] Could not terminate the root process: " + fallbackError.Message);
                    return false;
                }
            }
        }

        private void CloseProcess()
        {
            _process.OutputDataReceived -= OnOutput;
            _process.ErrorDataReceived -= OnError;
            _process.Dispose();
        }

        public void Dispose()
        {
            lock (_gate)
            {
                if (_disposed)
                    return;

                try
                {
                    if (!_completed)
                    {
                        if (!_process.HasExited)
                        {
                            if (!_wasKilled)
                                _wasKilled = TryKillTree();
                            if (_wasKilled)
                                _process.WaitForExit(DisposeWaitMs);
                        }
                        if (_process.HasExited)
                        {
                            _exitCode = _process.ExitCode;
                            if (Volatile.Read(ref _openStreams) == 0)
                                _process.WaitForExit();
                        }
                    }
                }
                finally
                {
                    _elapsed.Stop();
                    if (!_completed)
                        CloseProcess();
                    _disposed = true;
                }
            }
        }
    }
}
