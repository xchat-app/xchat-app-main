package com.oxchat.nostr.channel;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

import androidx.annotation.NonNull;

import com.android.installreferrer.api.InstallReferrerClient;
import com.android.installreferrer.api.InstallReferrerStateListener;
import com.android.installreferrer.api.ReferrerDetails;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Google Play's install referrer: the {@code referrer} parameter of the Play
 * link this install came from, e.g. {@code utm_source=xchat.chat&utm_campaign=<page>}
 * for a link on the website, or {@code utm_source=google-play&utm_medium=organic}
 * for a Play search. Read by the Dart side's Analytics.
 *
 * {@code get} answers {"referrer": "..."} or null when Play can't say (not
 * installed from Play, Play Store too old, service unavailable).
 *
 * {@code isTestLab} answers whether this is a Firebase Test Lab device, which
 * is what Play's pre-launch report runs on: their robots tap through the app
 * after every upload and must not count as users.
 */
public class InstallReferrerChannel implements FlutterPlugin, MethodChannel.MethodCallHandler {
    private MethodChannel channel;
    private Context context;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "com.oxchat.nostr/install_referrer");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        if ("isTestLab".equals(call.method)) {
            boolean testLab = false;
            try {
                testLab = "true".equals(Settings.System.getString(context.getContentResolver(), "firebase.test.lab"));
            } catch (Throwable ignored) {
            }
            result.success(testLab);
            return;
        }
        if (!"get".equals(call.method)) {
            result.notImplemented();
            return;
        }
        final Handler main = new Handler(Looper.getMainLooper());
        final AtomicBoolean replied = new AtomicBoolean(false);
        final InstallReferrerClient client;
        try {
            client = InstallReferrerClient.newBuilder(context).build();
        } catch (Throwable e) {
            result.success(null);
            return;
        }
        try {
            client.startConnection(new InstallReferrerStateListener() {
                @Override
                public void onInstallReferrerSetupFinished(int responseCode) {
                    Map<String, Object> answer = null;
                    if (responseCode == InstallReferrerClient.InstallReferrerResponse.OK) {
                        try {
                            ReferrerDetails details = client.getInstallReferrer();
                            answer = new HashMap<>();
                            String referrer = details.getInstallReferrer();
                            answer.put("referrer", referrer == null ? "" : referrer);
                        } catch (Throwable ignored) {
                            answer = null;
                        }
                    }
                    reply(answer);
                    try {
                        client.endConnection();
                    } catch (Throwable ignored) {
                    }
                }

                @Override
                public void onInstallReferrerServiceDisconnected() {
                    reply(null);
                }

                private void reply(Map<String, Object> answer) {
                    if (!replied.compareAndSet(false, true)) return;
                    main.post(() -> result.success(answer));
                }
            });
        } catch (Throwable e) {
            if (replied.compareAndSet(false, true)) result.success(null);
        }
    }
}
