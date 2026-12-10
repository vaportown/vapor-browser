// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#include <gtk/gtk.h>
#if GTK_MAJOR_VERSION == 4
#include <webkit/webkit.h>
#else
#include <webkit2/webkit2.h>
#endif
#include <stdio.h>

static GMainLoop *loop;
static int result = 1;

static gboolean timeout_page(gpointer data) {
    (void)data;
    fputs("The local page did not complete in 30 seconds.\n", stderr);
    g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

static void changed_title(WebKitWebView *view, GParamSpec *property, gpointer data) {
    (void)property;
    (void)data;
    if (g_strcmp0(webkit_web_view_get_title(view), "Continue complete") == 0) {
        result = 0;
        g_main_loop_quit(loop);
    }
}

int main(int argc, char **argv) {
    gchar *html = NULL;
    if (argc != 2 || !g_file_get_contents(argv[1], &html, NULL, NULL))
        return 2;
    loop = g_main_loop_new(NULL, FALSE);
#if GTK_MAJOR_VERSION == 4
    gtk_init();
    WebKitNetworkSession *session = webkit_network_session_new_ephemeral();
    GtkWidget *window = gtk_window_new();
    WebKitWebView *view = g_object_new(WEBKIT_TYPE_WEB_VIEW, "network-session", session, NULL);
    gtk_window_set_child(GTK_WINDOW(window), GTK_WIDGET(view));
    gtk_window_present(GTK_WINDOW(window));
#else
    gtk_init(&argc, &argv);
    WebKitWebContext *session = webkit_web_context_new_ephemeral();
    webkit_web_context_set_sandbox_enabled(session, TRUE);
    if (!webkit_web_context_get_sandbox_enabled(session)) {
        fputs("WebKitGTK requires its process sandbox.\n", stderr);
        return 1;
    }
    GtkWidget *window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    WebKitWebView *view = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(session));
    gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
    gtk_widget_show_all(window);
#endif
    g_signal_connect(view, "notify::title", G_CALLBACK(changed_title), NULL);
    webkit_web_view_load_html(view, html, NULL);
    g_timeout_add_seconds(30, timeout_page, NULL);
    g_main_loop_run(loop);
    printf("WebKitGTK %u.%u.%u, ephemeral session, page result %d\n",
           webkit_get_major_version(), webkit_get_minor_version(), webkit_get_micro_version(), result);
#if GTK_MAJOR_VERSION == 4
    gtk_window_destroy(GTK_WINDOW(window));
#else
    gtk_widget_destroy(window);
#endif
    g_object_unref(session);
    g_main_loop_unref(loop);
    g_free(html);
    return result;
}
