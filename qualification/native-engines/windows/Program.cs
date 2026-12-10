// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 1) return 2;
        string html = File.ReadAllText(args[0]);
        var profile = Directory.CreateTempSubdirectory("vapor-webview2-");
        using var window = new Form { ShowInTaskbar = false, Opacity = 0 };
        using var view = new WebView2 { Dock = DockStyle.Fill };
        window.Controls.Add(view);
        int result = 1;
        window.Shown += async (_, _) =>
        {
            try
            {
                await RunPage(view, profile.FullName, html);
                result = 0;
            }
            catch (Exception error) { Console.Error.WriteLine(error.Message); }
            finally { window.Close(); }
        };
        Application.Run(window);
        return result;
    }

    private static async Task RunPage(WebView2 view, string profile, string html)
    {
        var engine = await CoreWebView2Environment.CreateAsync(userDataFolder: profile);
        var exited = new TaskCompletionSource<bool>();
        engine.BrowserProcessExited += (_, _) => exited.TrySetResult(true);
        try
        {
            await view.EnsureCoreWebView2Async(engine);
            var completed = new TaskCompletionSource<bool>();
            view.CoreWebView2.NavigationCompleted += (_, nav) =>
            {
                if (nav.IsSuccess) completed.TrySetResult(true);
                else completed.TrySetException(new Exception(nav.WebErrorStatus.ToString()));
            };
            view.NavigateToString(html);
            await completed.Task.WaitAsync(TimeSpan.FromSeconds(30));
            string title = await view.CoreWebView2.ExecuteScriptAsync("document.title");
            if (title != "\"Continue complete\"") throw new Exception("Wrong page title: " + title);
            Console.WriteLine("WebView2 " + engine.BrowserVersionString + ", local page completed.");
        }
        finally
        {
            view.Dispose();
            await exited.Task.WaitAsync(TimeSpan.FromSeconds(30));
            Directory.Delete(profile, recursive: true);
        }
    }
}
