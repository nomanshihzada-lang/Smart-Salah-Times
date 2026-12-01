require "import"
import "android.widget.*"
import "com.androlua.*"
import "android.content.Context"
import "android.app.AlertDialog"
import "android.content.DialogInterface"
import "org.json.JSONObject"
import "android.view.WindowManager"
import "android.view.Gravity"
import "android.location.LocationManager"
import "android.location.Geocoder"
import "java.util.Locale"
import "java.util.HashMap"
import "java.net.URLEncoder"
import "java.io.File"
import "android.net.ConnectivityManager"
import "android.content.ClipboardManager"
import "android.content.ClipData"
import "android.content.Intent"
import "android.net.Uri"
import "android.media.MediaPlayer"
import "android.media.AudioManager"

local prefs = service.getSharedPreferences("SmartSalahTimeSettings", Context.MODE_PRIVATE)
local mainDlg
local openSettings
local updateMainMenu

local function saveSetting(key, value)
    prefs.edit().putString(key, tostring(value)).apply()
end

local function getSetting(key, defValue)
    return prefs.getString(key, defValue)
end

local function encodeURL(str)
    if not str then return "" end
    return URLEncoder.encode(tostring(str), "UTF-8")
end

-- Universal Http.get wrapper compatible with both AccessiMind SDK and Jieshuo (CSR)
local function safeHttpGet(url, headersTable, callback)
    if headersTable then
        local map = HashMap()
        for k, v in pairs(headersTable) do
            map.put(tostring(k), tostring(v))
        end
        local ok = pcall(function()
            Http.get(url, map, function(code, content)
                if callback then callback(code, content) end
            end)
        end)
        if ok then return end
    end

    local okSimple = pcall(function()
        Http.get(url, function(code, content)
            if callback then callback(code, content) end
        end)
    end)
    if not okSimple and callback then
        callback(-1, "Http.get failed")
    end
end

-- Copyable Error Dialog Box
local function showCopyableError(title, errorDetails)
    pcall(function()
        local context = service
        local scroll = ScrollView(context)
        local layout = LinearLayout(context)
        layout.setOrientation(1)
        layout.setPadding(45, 35, 45, 35)
        scroll.addView(layout)

        local tv = TextView(context)
        tv.setText(tostring(errorDetails))
        tv.setTextSize(15)
        tv.setTextIsSelectable(true)
        tv.setFocusable(true)
        tv.setPadding(0, 10, 0, 25)
        layout.addView(tv)

        local btnCopy = Button(context)
        btnCopy.setText("Copy Error")
        layout.addView(btnCopy)

        local btnClose = Button(context)
        btnClose.setText("[Back]")
        layout.addView(btnClose)

        local errDlg = AlertDialog.Builder(context)
            .setTitle(title or "Error Details")
            .setView(scroll)
            .create()
        errDlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
        errDlg.setCancelable(true)
        errDlg.setCanceledOnTouchOutside(false)

        btnCopy.setOnClickListener(function()
            pcall(function()
                local cm = context.getSystemService(Context.CLIPBOARD_SERVICE)
                local clip = ClipData.newPlainText("ErrorLog", tostring(errorDetails))
                cm.setPrimaryClip(clip)
                service.speak("Error copied to clipboard.")
            end)
        end)

        btnClose.setOnClickListener(function()
            errDlg.dismiss()
        end)

        errDlg.show()
        service.speak("Download error occurred. You can copy the error details.")
    end)
end

-- Check Internet Connection
local function isInternetAvailable()
    local connected = true
    pcall(function()
        local cm = service.getSystemService(Context.CONNECTIVITY_SERVICE)
        if cm then
            local netInfo = cm.getActiveNetworkInfo()
            if netInfo and netInfo.isConnected() then
                connected = true
            else
                connected = false
            end
        end
    end)
    return connected
end

-- Zero-Hang Native Async Downloader with Live Progress
local function downloadAzanSafe(azanName, urlList, savePath, onSuccess)
    if not isInternetAvailable() then
        showCopyableError("No Internet Connection", "Please turn on Wi-Fi or mobile data before downloading " .. tostring(azanName) .. ".")
        return
    end

    local context = service
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)

    local statusTv = TextView(context)
    statusTv.setText("Starting download...\n0 KB received")
    statusTv.setTextSize(17)
    statusTv.setFocusable(true)
    statusTv.setPadding(0, 10, 0, 25)
    layout.addView(statusTv)

    local btnCancel = Button(context)
    btnCancel.setText("Cancel")
    layout.addView(btnCancel)

    local progDlg = AlertDialog.Builder(context)
        .setTitle("Downloading " .. azanName)
        .setView(layout)
        .create()
    progDlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    progDlg.setCancelable(false)
    progDlg.setCanceledOnTouchOutside(false)
    progDlg.show()

    local isCancelled = false
    local isFinished = false
    local progTicker = Ticker()
    progTicker.Period = 700

    local function cleanupTicker()
        pcall(function() progTicker.stop() end)
    end

    btnCancel.setOnClickListener(function()
        isCancelled = true
        cleanupTicker()
        pcall(function() progDlg.dismiss() end)
        pcall(function()
            local f = File(savePath)
            if f.exists() then f.delete() end
        end)
        service.speak("Download cancelled.")
    end)

    local lastKb = 0
    progTicker.onTick = function()
        if isCancelled or isFinished then
            cleanupTicker()
            return
        end
        pcall(function()
            local f = File(savePath)
            if f.exists() then
                local bytes = f.length()
                local kb = math.floor(bytes / 1024)
                if kb ~= lastKb then
                    lastKb = kb
                    statusTv.setText("Downloading " .. azanName .. "\nDownloaded: " .. tostring(kb) .. " KB...")
                end
            end
        end)
    end
    progTicker.start()

    local headersMap = HashMap()
    headersMap.put("User-Agent", "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36")
    headersMap.put("Accept", "audio/mpeg, audio/*, */*")

    local function tryMirror(index)
        if isCancelled then return end
        local urlStr = urlList[index]
        if not urlStr then
            isFinished = true
            cleanupTicker()
            pcall(function() progDlg.dismiss() end)
            showCopyableError("Download Failed", "All download links failed for " .. tostring(azanName) .. ".\nPlease check your internet connection and try again.")
            return
        end

        pcall(function()
            local f = File(savePath)
            if f.exists() then f.delete() end
        end)

        local function handleDownloadResult(code, content)
            if isCancelled then return end
            local f = File(savePath)
            local size = f.exists() and f.length() or 0

            if code == 200 and size > 15000 then
                isFinished = true
                cleanupTicker()
                pcall(function() statusTv.setText("Completed: 100% (" .. tostring(math.floor(size / 1024)) .. " KB)") end)
                pcall(function() progDlg.dismiss() end)
                if onSuccess then onSuccess() end
            else
                pcall(function() if f.exists() then f.delete() end end)
                if urlList[index + 1] then
                    pcall(function() statusTv.setText("Trying backup server...\n0 KB received") end)
                    tryMirror(index + 1)
                else
                    isFinished = true
                    cleanupTicker()
                    pcall(function() progDlg.dismiss() end)
                    local detail = "Azan Download Failed\n"
                        .. "Azan: " .. tostring(azanName) .. "\n"
                        .. "HTTP Status Code: " .. tostring(code) .. "\n"
                        .. "Bytes Received: " .. tostring(size) .. "\n"
                        .. "URL: " .. tostring(urlStr)
                    showCopyableError("Download Error", detail)
                end
            end
        end

        local okCall, callErr = pcall(function()
            Http.download(urlStr, savePath, headersMap, handleDownloadResult)
        end)

        if not okCall then
            okCall, callErr = pcall(function()
                Http.download(urlStr, savePath, handleDownloadResult)
            end)
        end

        if not okCall then
            if urlList[index + 1] then
                tryMirror(index + 1)
            else
                isFinished = true
                cleanupTicker()
                pcall(function() progDlg.dismiss() end)
                showCopyableError("Runtime Error", "Download error:\n" .. tostring(callErr) .. "\nURL: " .. tostring(urlStr))
            end
        end
    end

    tryMirror(1)
end

-- Safe folder for downloaded Azans
local function getAzanDir()
    local dir = service.getFilesDir().getAbsolutePath() .. "/smart_salah_azans"
    local f = File(dir)
    if not f.exists() then
        f.mkdirs()
    end
    return dir
end

-- Default bundled azan.mp3 path inside plugin folder
local function getBundledAzanPath()
    local dir = ""
    if luajava and luajava.luadir then
        dir = tostring(luajava.luadir)
    end
    dir = dir:gsub("/$", "")
    return dir .. "/azan.mp3"
end

-- 14 Beautiful Melodious Azans
local azanList = {
    {
        name = "1. Makkah Azan (Masjid Al-Haram)",
        file = "azan_makkah.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a1.mp3",
            "https://archive.org/download/AdhanMakkah/Adhan%20Makkah.mp3"
        }
    },
    {
        name = "2. Madinah Azan (Masjid An-Nabawi)",
        file = "azan_madinah.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a2.mp3",
            "https://archive.org/download/AdhanMadinah/Adhan%20Madinah.mp3"
        }
    },
    {
        name = "3. Al-Aqsa Azan (Jerusalem)",
        file = "azan_aqsa.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a3.mp3",
            "https://archive.org/download/AdhanAlAqsa/Adhan%20Al-Aqsa.mp3"
        }
    },
    {
        name = "4. Mishary Rashid Alafasy Azan",
        file = "azan_mishary.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a4.mp3",
            "https://archive.org/download/AdhanMisharyRashidAlafasy/Adhan%20-%20Mishary%20Rashid%20Alafasy.mp3"
        }
    },
    {
        name = "5. Abdul Basit Abdul Samad Azan",
        file = "azan_abdulbasit.mp3",
        urls = {
            "https://archive.org/download/AdhanAbdulBasit/Adhan%20-%20Abdul%20Basit.mp3",
            "https://cdn.aladhan.com/audio/adhans/a7.mp3"
        }
    },
    {
        name = "6. Nasser Al-Qatami Azan",
        file = "azan_qatami.mp3",
        urls = {
            "https://archive.org/download/AdhanNasserAlQatami/Adhan%20-%20Nasser%20Al%20Qatami.mp3",
            "https://cdn.aladhan.com/audio/adhans/a1.mp3"
        }
    },
    {
        name = "7. Egypt Melodious Azan (Cairo)",
        file = "azan_egypt.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a7.mp3",
            "https://archive.org/download/AdhanEgypt/Adhan%20Egypt.mp3"
        }
    },
    {
        name = "8. Turkey Azan (Istanbul)",
        file = "azan_turkey.mp3",
        urls = {
            "https://archive.org/download/TurkishAdhan/Turkish%20Adhan.mp3",
            "https://cdn.aladhan.com/audio/adhans/a2.mp3"
        }
    },
    {
        name = "9. Kuwait Grand Mosque Azan",
        file = "azan_kuwait.mp3",
        urls = {
            "https://archive.org/download/AdhanKuwait/Adhan%20Kuwait.mp3",
            "https://cdn.aladhan.com/audio/adhans/a4.mp3"
        }
    },
    {
        name = "10. UAE / Dubai Azan",
        file = "azan_dubai.mp3",
        urls = {
            "https://archive.org/download/AdhanDubai/Adhan%20Dubai.mp3",
            "https://cdn.aladhan.com/audio/adhans/a1.mp3"
        }
    },
    {
        name = "11. Makkah Fajr Special Azan",
        file = "azan_makkah_fajr.mp3",
        urls = {
            "https://cdn.aladhan.com/audio/adhans/a9.mp3",
            "https://archive.org/download/FajrAdhanMakkah/Fajr%20Adhan%20Makkah.mp3"
        }
    },
    {
        name = "12. Madinah Fajr Special Azan",
        file = "azan_madinah_fajr.mp3",
        urls = {
            "https://archive.org/download/FajrAdhanMadinah/Fajr%20Adhan%20Madinah.mp3",
            "https://cdn.aladhan.com/audio/adhans/a9.mp3"
        }
    },
    {
        name = "13. Yusuf Islam Azan",
        file = "azan_yusuf.mp3",
        urls = {
            "https://archive.org/download/AdhanYusufIslam/Adhan%20-%20Yusuf%20Islam.mp3",
            "https://cdn.aladhan.com/audio/adhans/a3.mp3"
        }
    },
    {
        name = "14. Bosnian Soulful Azan",
        file = "azan_bosnia.mp3",
        urls = {
            "https://archive.org/download/BosnianAdhan/Bosnian%20Adhan.mp3",
            "https://cdn.aladhan.com/audio/adhans/a2.mp3"
        }
    }
}

-- Get currently active Azan path
local function getActiveAzanPath()
    local selectedPath = getSetting("selectedAzanPath", "")
    if selectedPath ~= "" and File(selectedPath).exists() then
        return selectedPath
    end
    return getBundledAzanPath()
end

-- Dismiss Global Azan Stop Dialog if open
local function dismissAzanStopDialog()
    pcall(function()
        if _G.SmartSalahAzanAlertDlg then
            _G.SmartSalahAzanAlertDlg.dismiss()
            _G.SmartSalahAzanAlertDlg = nil
        end
    end)
end

-- Azan Play & Stop Functions
local function stopAzan()
    dismissAzanStopDialog()
    pcall(function()
        if _G.SmartSalahMediaPlayer then
            if _G.SmartSalahMediaPlayer.isPlaying() then
                _G.SmartSalahMediaPlayer.stop()
            end
            _G.SmartSalahMediaPlayer.release()
            _G.SmartSalahMediaPlayer = nil
        end
    end)
end

-- Global Overlay Dialog Box when Azan starts (Works on Home Screen or anywhere)
local function showAzanStopDialog(prayerName)
    dismissAzanStopDialog()
    pcall(function()
        local context = service
        local layout = LinearLayout(context)
        layout.setOrientation(1)
        layout.setPadding(50, 40, 50, 40)

        local city = getSetting("city", "")
        local msg = "It is time for " .. tostring(prayerName or "Salah") .. " prayer."
        if city ~= "" and city ~= "Not Set" then
            msg = msg .. "\nCity: " .. city
        end
        msg = msg .. "\n\nAzan is now playing. Tap Stop Azan below to stop it."

        local tv = TextView(context)
        tv.setText(msg)
        tv.setTextSize(17)
        tv.setFocusable(true)
        tv.setPadding(0, 10, 0, 25)
        layout.addView(tv)

        local btnStop = Button(context)
        btnStop.setText("Stop Azan")
        layout.addView(btnStop)

        local alertDlg = AlertDialog.Builder(context)
            .setTitle("Smart Salah Times - Azan Alert")
            .setView(layout)
            .create()
        alertDlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
        alertDlg.setCancelable(false)
        alertDlg.setCanceledOnTouchOutside(false)
        alertDlg.setOnKeyListener(DialogInterface.OnKeyListener{
            onKey=function(d, k, ev)
                if k == 4 and ev.getAction() == 1 then
                    stopAzan()
                    service.speak("Azan stopped.")
                    return true
                end
                return false
            end
        })

        btnStop.setOnClickListener(function()
            stopAzan()
            service.speak("Azan stopped.")
        end)

        _G.SmartSalahAzanAlertDlg = alertDlg
        alertDlg.show()
    end)
end

local function playAzan(prayerName, showOverlay)
    stopAzan()
    local path = getActiveAzanPath()
    local f = File(path)
    if f.exists() then
        local ok, err = pcall(function()
            local mp = MediaPlayer()
            mp.setAudioStreamType(AudioManager.STREAM_MUSIC)
            mp.setDataSource(path)
            mp.prepare()
            mp.start()
            mp.setOnCompletionListener(MediaPlayer.OnCompletionListener{
                onCompletion = function(player)
                    dismissAzanStopDialog()
                    pcall(function()
                        player.release()
                        if _G.SmartSalahMediaPlayer == player then
                            _G.SmartSalahMediaPlayer = nil
                        end
                    end)
                end
            })
            _G.SmartSalahMediaPlayer = mp
            if showOverlay then
                showAzanStopDialog(prayerName)
            end
        end)
        if not ok then
            showCopyableError("Audio Playback Error", "Failed to play Azan file:\n" .. tostring(err) .. "\nPath: " .. tostring(path))
        end
    else
        service.speak("It is time for " .. (prayerName or "Salah") .. " prayer. Please download an Azan from Settings.")
    end
end

-- Download & Select Azan Menu
local function openAzanMenu()
    local dir = getAzanDir()
    local currentPath = getActiveAzanPath()
    local items = {}

    table.insert(items, "Test / Stop Active Azan")

    for i, az in ipairs(azanList) do
        local fullPath = dir .. "/" .. az.file
        local exists = File(fullPath).exists()
        local status = exists and " [Downloaded]" or " [Tap to Download]"
        if fullPath == currentPath then
            status = " [Active]"
        end
        table.insert(items, az.name .. status)
    end

    local bundledPath = getBundledAzanPath()
    if File(bundledPath).exists() then
        local bStatus = (bundledPath == currentPath) and " [Active]" or " [Local]"
        table.insert(items, "Default Bundled Azan" .. bStatus)
    end

    table.insert(items, "[Back]")

    local layout = {ListView, id="azanListView", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    azanListView.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Download & Select Azan (14 Voices)")
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                openSettings()
                return true
            end
            return false
        end
    })
    dlg.show()

    azanListView.onItemClick = function(l, v, pos)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            openSettings()
            return
        end

        if txt == "Test / Stop Active Azan" then
            if _G.SmartSalahMediaPlayer and _G.SmartSalahMediaPlayer.isPlaying() then
                stopAzan()
                service.speak("Azan stopped.")
            else
                service.speak("Playing active Azan.")
                playAzan("Test", false)
            end
            return
        end

        if string.find(txt, "Default Bundled Azan") then
            saveSetting("selectedAzanPath", bundledPath)
            saveSetting("selectedAzanName", "Default Bundled Azan")
            service.speak("Default Bundled Azan selected.")
            dlg.dismiss()
            openAzanMenu()
            return
        end

        local az = azanList[pos]
        if not az then return end

        local savePath = dir .. "/" .. az.file
        if File(savePath).exists() then
            saveSetting("selectedAzanPath", savePath)
            saveSetting("selectedAzanName", az.name)
            service.speak(az.name .. " is now set as your Azan.")
            dlg.dismiss()
            openAzanMenu()
        else
            service.speak("Downloading " .. az.name)
            downloadAzanSafe(az.name, az.urls, savePath, function()
                saveSetting("selectedAzanPath", savePath)
                saveSetting("selectedAzanName", az.name)
                service.speak(az.name .. " downloaded and automatically set.")
                dlg.dismiss()
                openAzanMenu()
            end)
        end
    end
end

-- Helper: Convert 24h to 12h
local function to12h(t)
    local h, m = tostring(t):match("(%d%d):(%d%d)")
    if not h or not m then return tostring(t) end
    h = tonumber(h)
    local s = h >= 12 and "PM" or "AM"
    h = h % 12
    h = h == 0 and 12 or h
    return string.format("%02d:%s %s", h, m, s)
end

-- Helper: Parse HH:MM to total minutes from midnight
local function toMinutes(t)
    local h, m = tostring(t):match("(%d%d):(%d%d)")
    if not h or not m then return nil end
    return tonumber(h) * 60 + tonumber(m)
end

-- Helper: Convert total minutes (wrapping 24h) back to HH:MM 24h string
local function fromMinutes24(totalMins)
    local m = totalMins % 1440
    if m < 0 then m = m + 1440 end
    local h = math.floor(m / 60)
    local min = m % 60
    return string.format("%02d:%02d", h, min)
end

-- Helper: Calculate Nafl & Sunnah timings (Tahajjud, Ishraq, Chasht, Zawal, Awwabin)
local function calculateExtraTimings(timings)
    local fajrM = toMinutes(timings.Fajr)
    local sunriseM = toMinutes(timings.Sunrise)
    local dhuhrM = toMinutes(timings.Dhuhr)
    local maghribM = toMinutes(timings.Maghrib)
    local ishaM = toMinutes(timings.Isha)

    -- Tahajjud: Last 1/3 of the night (Maghrib to Fajr) until Fajr
    local tahajjudStr = "N/A"
    if timings.Lastthird and timings.Lastthird ~= "" then
        tahajjudStr = to12h(timings.Lastthird) .. " to " .. to12h(timings.Fajr)
    elseif maghribM and fajrM then
        local nightDuration = (1440 - maghribM) + fajrM
        local lastThirdStart = maghribM + math.floor((nightDuration * 2) / 3)
        tahajjudStr = to12h(fromMinutes24(lastThirdStart)) .. " to " .. to12h(timings.Fajr)
    end

    -- Ishraq: 15 minutes after Sunrise
    local ishraqStr = "N/A"
    local ishraqStartM = nil
    if sunriseM then
        ishraqStartM = sunriseM + 15
        ishraqStr = to12h(fromMinutes24(ishraqStartM))
    end

    -- Zawal (Makruh Time): 10 minutes before Dhuhr until Dhuhr
    local zawalStr = "N/A"
    local zawalStartM = nil
    if dhuhrM then
        zawalStartM = dhuhrM - 10
        zawalStr = to12h(fromMinutes24(zawalStartM)) .. " to " .. to12h(timings.Dhuhr)
    end

    -- Chasht (Duha): After Ishraq until Zawal starts
    local chashtStr = "N/A"
    if ishraqStartM and zawalStartM then
        chashtStr = to12h(fromMinutes24(ishraqStartM + 5)) .. " to " .. to12h(fromMinutes24(zawalStartM))
    end

    -- Awwabin: 15 minutes after Maghrib until Isha
    local awwabinStr = "N/A"
    if maghribM and ishaM then
        awwabinStr = to12h(fromMinutes24(maghribM + 15)) .. " to " .. to12h(timings.Isha)
    end

    return {
        Tahajjud = tahajjudStr,
        Ishraq = ishraqStr,
        Chasht = chashtStr,
        Zawal = zawalStr,
        Awwabin = awwabinStr
    }
end

-- Helper: Format minutes into human readable duration (e.g., 1h 45m)
local function formatDuration(mins)
    if mins <= 0 then return "Now" end
    local h = math.floor(mins / 60)
    local m = mins % 60
    if h > 0 and m > 0 then
        return tostring(h) .. "h " .. tostring(m) .. "m"
    elseif h > 0 then
        return tostring(h) .. "h"
    else
        return tostring(m) .. "m"
    end
end

-- Helper: Unique cache signature for current settings
local function getCacheSignature()
    local ym = os.date("%Y-%m")
    local city = getSetting("city", "Not Set")
    local country = getSetting("country", "Pakistan")
    local method = getSetting("method", "1")
    local school = getSetting("school", "1")
    local useCoords = getSetting("useCoords", "false")
    local lat = getSetting("lat", "")
    local lon = getSetting("lon", "")
    if useCoords == "true" and lat ~= "" and lon ~= "" then
        return ym .. "|" .. lat .. "," .. lon .. "|" .. method .. "|" .. school
    else
        return ym .. "|" .. city .. "," .. country .. "|" .. method .. "|" .. school
    end
end

-- Get today's timings & Hijri date from Offline Cache
local function getTodayTimingsFromCache()
    local raw = getSetting("monthlyCache", "")
    if raw == "" then return nil end
    local ok, result = pcall(function()
        local root = JSONObject(raw)
        local ym = os.date("%Y-%m")
        if root.optString("monthKey", "") ~= ym then
            return nil
        end
        local days = root.optJSONObject("days")
        if not days then return nil end
        local todayDay = os.date("%d")
        local todayObj = days.optJSONObject(todayDay)
        if not todayObj then return nil end
        return {
            Fajr = todayObj.optString("Fajr", ""),
            Sunrise = todayObj.optString("Sunrise", ""),
            Dhuhr = todayObj.optString("Dhuhr", ""),
            Asr = todayObj.optString("Asr", ""),
            Maghrib = todayObj.optString("Maghrib", ""),
            Isha = todayObj.optString("Isha", ""),
            Lastthird = todayObj.optString("Lastthird", ""),
            Hijri = todayObj.optString("Hijri", "")
        }
    end)
    if ok then return result end
    return nil
end

-- Calculate Next Prayer & Remaining Countdown
local function getNextPrayerSummary()
    local timings = getTodayTimingsFromCache()
    if not timings then
        return "Next Salah: Syncing schedule..."
    end

    local nowH = tonumber(os.date("%H"))
    local nowM = tonumber(os.date("%M"))
    local nowTotal = nowH * 60 + nowM

    local order = {
        {name = "Fajr", time = timings.Fajr},
        {name = "Dhuhr", time = timings.Dhuhr},
        {name = "Asr", time = timings.Asr},
        {name = "Maghrib", time = timings.Maghrib},
        {name = "Isha", time = timings.Isha}
    }

    for _, p in ipairs(order) do
        local pMin = toMinutes(p.time)
        if pMin and pMin > nowTotal then
            local diff = pMin - nowTotal
            return "Next Salah: " .. p.name .. " at " .. to12h(p.time) .. " (in " .. formatDuration(diff) .. ")"
        end
    end

    local fajrMin = toMinutes(timings.Fajr)
    if fajrMin then
        local diff = (1440 - nowTotal) + fajrMin
        return "Next Salah: Fajr at " .. to12h(timings.Fajr) .. " (in " .. formatDuration(diff) .. ")"
    end

    return "Next Salah: Fajr"
end

-- Download Monthly Timings & Hijri Dates and Save to Offline Cache
local function fetchMonthlyCache(silent, callback)
    if not isInternetAvailable() then
        if not silent then service.speak("No internet connection.") end
        if callback then callback(false) end
        return
    end

    local year = os.date("%Y")
    local month = os.date("%m")
    local city = getSetting("city", "Not Set")
    local country = getSetting("country", "Pakistan")
    local method = getSetting("method", "1")
    local school = getSetting("school", "1")
    local useCoords = getSetting("useCoords", "false")
    local lat = getSetting("lat", "")
    local lon = getSetting("lon", "")

    if city == "Not Set" and (lat == "" or lon == "") then
        if callback then callback(false) end
        return
    end

    local url
    if useCoords == "true" and lat ~= "" and lon ~= "" then
        url = "https://api.aladhan.com/v1/calendar/" .. year .. "/" .. month .. "?latitude=" .. encodeURL(lat) .. "&longitude=" .. encodeURL(lon) .. "&method=" .. method .. "&school=" .. school
    else
        url = "https://api.aladhan.com/v1/calendarByCity/" .. year .. "/" .. month .. "?city=" .. encodeURL(city) .. "&country=" .. encodeURL(country) .. "&method=" .. method .. "&school=" .. school
    end

    if not silent then
        service.speak("Updating monthly offline Salah timings, please wait.")
    end

    safeHttpGet(url, {["User-Agent"]="SmartSalahTimes/1.3"}, function(code, content)
        if code == 200 and content then
            local ok = pcall(function()
                local json = JSONObject(content)
                local dataArr = json.getJSONArray("data")
                local daysObj = JSONObject()
                for i = 0, dataArr.length() - 1 do
                    local dayItem = dataArr.getJSONObject(i)
                    local dateObj = dayItem.getJSONObject("date")
                    local gDate = dateObj.getJSONObject("gregorian")
                    local dayNum = gDate.getString("day")

                    local hijriStr = ""
                    pcall(function()
                        local hDate = dateObj.optJSONObject("hijri")
                        if hDate then
                            local hDay = hDate.optString("day", "")
                            local hMonthObj = hDate.optJSONObject("month")
                            local hMonth = hMonthObj and hMonthObj.optString("en", "") or ""
                            local hYear = hDate.optString("year", "")
                            if hDay ~= "" and hMonth ~= "" then
                                hijriStr = hDay .. " " .. hMonth .. " " .. hYear .. " AH"
                            end
                        end
                    end)

                    local t = dayItem.getJSONObject("timings")
                    local clean = JSONObject()
                    clean.put("Fajr", t.getString("Fajr"):match("(%d%d:%d%d)") or "")
                    clean.put("Sunrise", t.getString("Sunrise"):match("(%d%d:%d%d)") or "")
                    clean.put("Dhuhr", t.getString("Dhuhr"):match("(%d%d:%d%d)") or "")
                    clean.put("Asr", t.getString("Asr"):match("(%d%d:%d%d)") or "")
                    clean.put("Maghrib", t.getString("Maghrib"):match("(%d%d:%d%d)") or "")
                    clean.put("Isha", t.getString("Isha"):match("(%d%d:%d%d)") or "")
                    clean.put("Lastthird", (t.has("Lastthird") and t.getString("Lastthird"):match("(%d%d:%d%d)")) or "")
                    clean.put("Hijri", hijriStr)
                    daysObj.put(dayNum, clean)
                end
                local root = JSONObject()
                root.put("monthKey", year .. "-" .. month)
                root.put("signature", getCacheSignature())
                root.put("days", daysObj)
                saveSetting("monthlyCache", root.toString())
                saveSetting("cacheSignature", getCacheSignature())
            end)
            if ok then
                pcall(function()
                    if mainDlg and mainDlg.isShowing() then
                        updateMainMenu()
                    end
                end)
                if not silent then service.speak("Monthly offline timings saved.") end
                if callback then callback(true) end
                return
            end
        end
        if not silent then service.speak("Could not update monthly cache. Check internet.") end
        if callback then callback(false) end
    end)
end

-- Background Auto-Azan Checker & Live Countdown Updater
local function startAzanBackgroundService()
    if _G.SmartSalahAzanTicker then
        pcall(function() _G.SmartSalahAzanTicker.stop() end)
        _G.SmartSalahAzanTicker = nil
    end

    local lastMinuteChecked = ""
    local ticker = Ticker()
    ticker.Period = 20000
    ticker.onTick = function()
        local nowHM = os.date("%H:%M")

        if nowHM ~= lastMinuteChecked then
            lastMinuteChecked = nowHM
            pcall(function()
                if mainDlg and mainDlg.isShowing() then
                    updateMainMenu()
                end
            end)
        end

        if getSetting("autoAzan", "true") ~= "true" then
            return
        end

        local timings = getTodayTimingsFromCache()
        if not timings then return end

        local todayStr = os.date("%Y-%m-%d")
        local prayers = {"Fajr", "Dhuhr", "Asr", "Maghrib", "Isha"}

        for _, pName in ipairs(prayers) do
            if timings[pName] == nowHM then
                local trigKey = todayStr .. "_" .. pName
                if getSetting("lastAzanTriggered", "") ~= trigKey then
                    saveSetting("lastAzanTriggered", trigKey)
                    playAzan(pName, true)
                end
                break
            end
        end
    end
    ticker.start()
    _G.SmartSalahAzanTicker = ticker
end

-- Automatic Location Scan (GPS/Network + IP Fallback - Fixed for AccessiMind & Jieshuo)
local function scanLocation(callback)
    service.speak("Scanning your current location, please wait.")
    local lat, lon = nil, nil

    pcall(function()
        local lm = service.getSystemService(Context.LOCATION_SERVICE)
        if lm then
            local providers = lm.getProviders(true)
            local bestLoc = nil
            for i = 0, providers.size() - 1 do
                local l = lm.getLastKnownLocation(providers.get(i))
                if l then
                    if not bestLoc or l.getAccuracy() < bestLoc.getAccuracy() then
                        bestLoc = l
                    end
                end
            end
            if bestLoc then
                lat = tostring(bestLoc.getLatitude())
                lon = tostring(bestLoc.getLongitude())
            end
        end
    end)

    if lat and lon then
        saveSetting("lat", lat)
        saveSetting("lon", lon)
        saveSetting("useCoords", "true")

        local city, country = nil, nil
        pcall(function()
            local geocoder = Geocoder(service, Locale.getDefault())
            local addrs = geocoder.getFromLocation(tonumber(lat), tonumber(lon), 1)
            if addrs and addrs.size() > 0 then
                local addr = addrs.get(0)
                city = addr.getLocality() or addr.getSubAdminArea() or addr.getAdminArea()
                country = addr.getCountryName()
            end
        end)

        if city and city ~= "" then
            saveSetting("city", city)
            saveSetting("country", country or "Pakistan")
            service.speak("Location detected: " .. city)
            fetchMonthlyCache(true, function()
                if callback then callback(true, city, country or "") end
            end)
            return
        elseif isInternetAvailable() then
            local revUrl = "https://nominatim.openstreetmap.org/reverse?format=json&lat=" .. encodeURL(lat) .. "&lon=" .. encodeURL(lon)
            safeHttpGet(revUrl, {["User-Agent"]="SmartSalahTimes/1.3"}, function(code, content)
                if code == 200 and content then
                    pcall(function()
                        local j = JSONObject(content)
                        local addr = j.optJSONObject("address")
                        if addr then
                            city = addr.optString("city", "")
                            if city == "" then city = addr.optString("town", "") end
                            if city == "" then city = addr.optString("village", "") end
                            if city == "" then city = addr.optString("county", "Current Location") end
                            country = addr.optString("country", "Pakistan")
                            saveSetting("city", city)
                            saveSetting("country", country)
                        end
                    end)
                end
                local finalCity = getSetting("city", "Current Location")
                service.speak("Location detected: " .. finalCity)
                fetchMonthlyCache(true, function()
                    if callback then callback(true, finalCity, getSetting("country", "")) end
                end)
            end)
            return
        end
    end

    if isInternetAvailable() then
        safeHttpGet("https://ipwho.is/", {["User-Agent"]="SmartSalahTimes/1.3"}, function(code, content)
            if code == 200 and content then
                local j = JSONObject(content)
                if j.optBoolean("success") then
                    local city = j.optString("city", "Unknown")
                    local country = j.optString("country", "Unknown")
                    local ipLat = tostring(j.optDouble("latitude", 0))
                    local ipLon = tostring(j.optDouble("longitude", 0))
                    saveSetting("city", city)
                    saveSetting("country", country)
                    if ipLat ~= "0" and ipLon ~= "0" then
                        saveSetting("lat", ipLat)
                        saveSetting("lon", ipLon)
                        saveSetting("useCoords", "true")
                    else
                        saveSetting("useCoords", "false")
                    end
                    service.speak("Location detected: " .. city)
                    fetchMonthlyCache(true, function()
                        if callback then callback(true, city, country) end
                    end)
                    return
                end
            end
            service.speak("Unable to detect location. Using saved city.")
            if callback then callback(false, getSetting("city", "Not Set"), getSetting("country", "")) end
        end)
    else
        service.speak("Offline mode. Using saved city.")
        if callback then callback(false, getSetting("city", "Not Set"), getSetting("country", "")) end
    end
end

local function selectOption(title, key, options, values)
    table.insert(options, "[Back]")
    local layout = {ListView, id="optList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    optList.adapter = SingleLineAdapter(service, String(options))
    dlg.setTitle(title)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                openSettings()
                return true
            end
            return false
        end
    })
    optList.onItemClick = function(l, v, pos)
        if pos == #options - 1 then
            dlg.dismiss()
            openSettings()
            return
        end
        saveSetting(key, values[pos + 1])
        service.speak(options[pos + 1] .. " Selected")
        fetchMonthlyCache(true, nil)
    end
    dlg.show()
end

-- Build formatted Salah Timings text for Share & Copy (Includes Nafl & Sunnah timings)
local function buildSalahShareText(timings, city, country)
    local locationLine = city .. (country ~= "" and (", " .. country) or "")
    local hijriLine = (timings.Hijri and timings.Hijri ~= "") and ("\nIslamic Date: " .. timings.Hijri) or ""
    local gregDate = os.date("%d %b %Y")
    local extra = calculateExtraTimings(timings)

    return "🕌 *Smart Salah Times*\n"
        .. "📍 Location: " .. locationLine .. "\n"
        .. "📅 Date: " .. gregDate .. hijriLine .. "\n\n"
        .. "*Obligatory & Daily Timings:*\n"
        .. "• Fajr: " .. to12h(timings.Fajr) .. "\n"
        .. "• Sunrise: " .. to12h(timings.Sunrise) .. "\n"
        .. "• Dhuhr: " .. to12h(timings.Dhuhr) .. "\n"
        .. "• Asr: " .. to12h(timings.Asr) .. "\n"
        .. "• Maghrib: " .. to12h(timings.Maghrib) .. "\n"
        .. "• Isha: " .. to12h(timings.Isha) .. "\n\n"
        .. "*Nafl, Sunnah & Makruh Timings:*\n"
        .. "• Tahajjud: " .. extra.Tahajjud .. "\n"
        .. "• Ishraq: " .. extra.Ishraq .. "\n"
        .. "• Chasht (Duha): " .. extra.Chasht .. "\n"
        .. "• Zawal (Makruh): " .. extra.Zawal .. "\n"
        .. "• Awwabin: " .. extra.Awwabin .. "\n\n"
        .. "Shared via Smart Salah Times (All Technology Update)"
end

-- Copy Today's Salah Timings to Clipboard
local function copySalahTimings(timings, city, country)
    local textToCopy = buildSalahShareText(timings, city, country)
    pcall(function()
        local cm = service.getSystemService(Context.CLIPBOARD_SERVICE)
        local clip = ClipData.newPlainText("SalahTimings", textToCopy)
        cm.setPrimaryClip(clip)
        service.speak("Salah timings copied to clipboard.")
    end)
end

-- Share Today's Salah Timings & Close App Dialogs Cleanly
local function shareSalahTimings(timings, city, country, timingsDlg)
    local shareText = buildSalahShareText(timings, city, country)
    pcall(function()
        if timingsDlg then timingsDlg.dismiss() end
        if mainDlg then mainDlg.dismiss() end
        service.speak("Sharing Salah timings.")
        local sendIntent = Intent(Intent.ACTION_SEND)
        sendIntent.setType("text/plain")
        sendIntent.putExtra(Intent.EXTRA_SUBJECT, "Salah Timings - " .. city)
        sendIntent.putExtra(Intent.EXTRA_TEXT, shareText)
        local chooser = Intent.createChooser(sendIntent, "Share Salah Timings")
        chooser.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        service.startActivity(chooser)
    end)
end

local function displayTimingsDialog(timings, city, country)
    mainDlg.hide()
    local extra = calculateExtraTimings(timings)

    local items = {
        "City: " .. city .. (country ~= "" and (", " .. country) or ""),
        "Gregorian Date: " .. os.date("%d %b %Y")
    }

    if timings.Hijri and timings.Hijri ~= "" then
        table.insert(items, "Islamic Date: " .. timings.Hijri)
    end

    table.insert(items, "Fajr: " .. to12h(timings.Fajr))
    table.insert(items, "Sunrise: " .. to12h(timings.Sunrise))
    table.insert(items, "Dhuhr: " .. to12h(timings.Dhuhr))
    table.insert(items, "Asr: " .. to12h(timings.Asr))
    table.insert(items, "Maghrib: " .. to12h(timings.Maghrib))
    table.insert(items, "Isha: " .. to12h(timings.Isha))
    table.insert(items, "--- Nafl & Sunnah Timings ---")
    table.insert(items, "Tahajjud: " .. extra.Tahajjud)
    table.insert(items, "Ishraq: " .. extra.Ishraq)
    table.insert(items, "Chasht (Duha): " .. extra.Chasht)
    table.insert(items, "Zawal (Makruh Time): " .. extra.Zawal)
    table.insert(items, "Awwabin: " .. extra.Awwabin)
    table.insert(items, "Share Salah Timings")
    table.insert(items, "Copy Salah Timings")
    table.insert(items, "[Back]")

    local layout = {ListView, id="timeList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    timeList.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Smart Salah Times - " .. city)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })
    dlg.show()
    timeList.onItemClick = function(l, v, p)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            mainDlg.show()
        elseif txt == "Share Salah Timings" then
            shareSalahTimings(timings, city, country, dlg)
        elseif txt == "Copy Salah Timings" then
            copySalahTimings(timings, city, country)
        end
    end
end

local function showTimes()
    local city = getSetting("city", "Not Set")
    local country = getSetting("country", "Pakistan")
    local cached = getTodayTimingsFromCache()

    if cached and getSetting("cacheSignature", "") == getCacheSignature() then
        displayTimingsDialog(cached, city, country)
        return
    end

    if not isInternetAvailable() then
        if cached then
            service.speak("Offline mode. Showing saved timings.")
            displayTimingsDialog(cached, city, country)
        else
            service.speak("No internet connection and no offline timings saved. Please connect to internet once.")
        end
        return
    end

    service.speak("Loading " .. city .. " Salah times.")
    fetchMonthlyCache(true, function(ok)
        local fresh = getTodayTimingsFromCache()
        if ok and fresh then
            displayTimingsDialog(fresh, city, country)
        elseif cached then
            service.speak("Showing saved offline timings.")
            displayTimingsDialog(cached, city, country)
        else
            service.speak("Network error and no offline timings saved. Please check your internet connection.")
        end
    end)
end

openSettings = function()
    local schoolName = getSetting("school", "1") == "0" and "Shafi/Other" or "Hanafi"
    local methods = {["1"]="UIS Karachi", ["2"]="ISNA", ["3"]="MWL", ["4"]="Umm Al-Qura", ["5"]="Egyptian General", ["7"]="Tehran", ["8"]="Dubai", ["13"]="Turkey"}
    local methodIdx = getSetting("method", "1")
    local methodName = methods[methodIdx] or "Unknown"
    local azanStatus = getSetting("autoAzan", "true") == "true" and "ON" or "OFF"
    local activeAzanName = getSetting("selectedAzanName", "Default")

    local items = {
        "Auto Azan (Current: " .. azanStatus .. ")",
        "Download & Select Azan (Current: " .. activeAzanName .. ")",
        "Test / Stop Azan",
        "Refresh Monthly Offline Cache",
        "Select City (Current: " .. getSetting("city", "Not Set") .. ")",
        "Set Fiqh (Current: " .. schoolName .. ")",
        "Set Method (Current: " .. methodName .. ")",
        "[Back]"
    }

    local layout = {ListView, id="setList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    setList.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Smart Salah Times - Settings")
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(dialog, keyCode, event)
            if keyCode == 4 and event.getAction() == 1 then
                dlg.dismiss()
                updateMainMenu()
                mainDlg.show()
                return true
            end
            return false
        end
    })
    dlg.show()

    setList.onItemClick = function(l, v)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            updateMainMenu()
            mainDlg.show()
            return
        end

        if string.find(txt, "Auto Azan") then
            local cur = getSetting("autoAzan", "true") == "true"
            if cur then
                saveSetting("autoAzan", "false")
                stopAzan()
                service.speak("Auto Azan turned OFF")
            else
                saveSetting("autoAzan", "true")
                startAzanBackgroundService()
                service.speak("Auto Azan turned ON")
            end
            dlg.dismiss()
            openSettings()
            return
        elseif string.find(txt, "Download & Select Azan") then
            dlg.dismiss()
            openAzanMenu()
            return
        elseif string.find(txt, "Test / Stop Azan") then
            if _G.SmartSalahMediaPlayer and _G.SmartSalahMediaPlayer.isPlaying() then
                stopAzan()
                service.speak("Azan stopped")
            else
                service.speak("Playing active Azan")
                playAzan("Test", true)
            end
            return
        elseif string.find(txt, "Refresh Monthly Offline Cache") then
            fetchMonthlyCache(false, nil)
            return
        end

        dlg.dismiss()

        if string.find(txt, "Select City") then
            local edit = EditText(service)
            edit.setHint("Search city...")
            local list = ListView(service)
            local nms, ctrs, lats, lons = {}, {}, {}, {}
            local offset = 0
            local currentQuery = ""
            local function loadCities(q, append)
                if not append then offset = 0 end
                local url = "https://geocoding-api.open-meteo.com/v1/search?name="..encodeURL(q).."&count=50&language=en&format=json"
                safeHttpGet(url, {["User-Agent"]="SmartSalahTimes/1.3"}, function(c, content)
                    if c == 200 and content ~= nil and content:sub(1,1) == "{" then
                        local j = JSONObject(content)
                        if j.has("results") and not j.isNull("results") then
                            local ary = j.getJSONArray("results")
                            if ary.length() > 0 then
                                if not append then nms, ctrs, lats, lons = {}, {}, {}, {} end
                                for i=0, ary.length()-1 do
                                    local o = ary.getJSONObject(i)
                                    local cityName = o.getString("name")
                                    local countryName = o.has("country") and o.getString("country") or "Unknown"
                                    local cLat = o.has("latitude") and tostring(o.getDouble("latitude")) or ""
                                    local cLon = o.has("longitude") and tostring(o.getDouble("longitude")) or ""
                                    table.insert(nms, cityName .. " (" .. countryName .. ")")
                                    table.insert(ctrs, countryName)
                                    table.insert(lats, cLat)
                                    table.insert(lons, cLon)
                                end
                                local lastPos = list.getFirstVisiblePosition()
                                list.adapter = SingleLineAdapter(service, String(nms))
                                if append then list.setSelection(lastPos) end
                            else
                                if not append then service.speak("No cities found.") end
                            end
                        else
                            if not append then service.speak("No results found. Try another name.") end
                        end
                    else
                        service.speak("Connection failed. Check internet.")
                    end
                end)
            end
            loadCities("a", false)
            edit.addTextChangedListener({
                onTextChanged = function(s)
                    currentQuery = tostring(s)
                    if #currentQuery > 0 then loadCities(currentQuery, false) else loadCities("a", false) end
                end
            })
            list.setOnScrollListener({
                onScrollStateChanged = function(l, state)
                    if state == 0 and list.getLastVisiblePosition() == #nms - 1 then
                        offset = offset + 50
                        loadCities(currentQuery ~= "" and currentQuery or "a", true)
                    end
                end
            })
            local locateBtn = Button(service)
            locateBtn.setText("Scan My Location (GPS / Auto)")
            local backBtn = Button(service)
            backBtn.setText("[Back]")
            local layout = LinearLayout(service)
            layout.setOrientation(1)
            layout.addView(locateBtn)
            layout.addView(edit)
            layout.addView(list)
            layout.addView(backBtn)
            local cityDlg = LuaDialog(service)
            cityDlg.setTitle("Select City")
            cityDlg.setCanceledOnTouchOutside(false)
            cityDlg.setOnKeyListener(DialogInterface.OnKeyListener{
                onKey=function(d, k, ev)
                    if k == 4 and ev.getAction() == 1 then
                        cityDlg.dismiss()
                        openSettings()
                        return true
                    end
                    return false
                end
            })
            cityDlg.setView(layout)
            backBtn.setOnClickListener(function()
                cityDlg.dismiss()
                openSettings()
            end)
            locateBtn.setOnClickListener(function()
                scanLocation(function(ok, city, country)
                    if ok then
                        local resDlg = LuaDialog(service)
                        resDlg.setTitle("Location Found")
                        resDlg.setMessage("City: " .. city .. "\nCountry: " .. country)
                        resDlg.setButton("OK", function()
                            resDlg.dismiss()
                            cityDlg.dismiss()
                            openSettings()
                        end)
                        resDlg.show()
                    end
                end)
            end)
            list.onItemClick = function(l, v, p)
                local full = nms[p + 1]
                saveSetting("city", full:match("^(.-)%s%("))
                saveSetting("country", ctrs[p + 1])
                if lats[p + 1] ~= "" and lons[p + 1] ~= "" then
                    saveSetting("lat", lats[p + 1])
                    saveSetting("lon", lons[p + 1])
                    saveSetting("useCoords", "true")
                else
                    saveSetting("useCoords", "false")
                end
                service.speak("Selected: " .. full)
                fetchMonthlyCache(true, nil)
            end
            cityDlg.show()
        elseif string.find(txt, "Set Fiqh") then
            local opts = {"Shafi, Maliki, Hanbali", "Hanafi"}
            local vals = {"0", "1"}
            selectOption("Select Fiqh for Asr", "school", opts, vals)
        elseif string.find(txt, "Set Method") then
            local opts = {"University of Islamic Sciences, Karachi", "Islamic Society of North America", "Muslim World League", "Umm Al-Qura University, Makkah", "Egyptian General Authority of Survey", "Institute of Geophysics, University of Tehran", "Gulf Region (Dubai)", "Turkey"}
            local vals = {"1", "2", "3", "4", "5", "7", "8", "13"}
            selectOption("Select Calculation Method", "method", opts, vals)
        end
    end
end

local function openUrl(url, label)
    service.speak("Opening " .. label)
    local intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
    intent.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    service.startActivity(intent)
end

-- Social Media Support Section
local function showSocialMedia()
    local items = {
        "YouTube Channel: All Technology Updates",
        "WhatsApp Group",
        "WhatsApp Channel",
        "[Back]"
    }
    local layout = {ListView, id="socialList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    socialList.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Social Media Support")
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })
    dlg.show()

    socialList.onItemClick = function(l, v, pos)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            mainDlg.show()
        elseif string.find(txt, "YouTube") then
            openUrl("https://www.youtube.com/@0786-e9u", "YouTube Channel")
            dlg.dismiss()
            mainDlg.dismiss()
        elseif string.find(txt, "WhatsApp Group") then
            openUrl("https://chat.whatsapp.com/JGz8fgOFXth9cTWh3IRF7s?s=cl&p=a&iam=2", "WhatsApp Group")
            dlg.dismiss()
            mainDlg.dismiss()
        elseif string.find(txt, "WhatsApp Channel") then
            openUrl("https://whatsapp.com/channel/0029Vb8tKjlK0IBnVVzfv50a", "WhatsApp Channel")
            dlg.dismiss()
            mainDlg.dismiss()
        end
    end
end

-- Separate What's New Section (Version 1.3 Only - Includes AccessiMind SDK Bug Fix)
local function showWhatsNew()
    local context = service
    local scroll = ScrollView(context)
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)
    scroll.addView(layout)

    local whatsNewText = [[What's New in Version 1.3:

• AccessiMind Screen Reader Compatibility Fix: Resolved the 'Http.get Invalid method call / Invalid Parameters' runtime error in AccessiMind SDK during location scanning and API requests so the plugin runs smoothly on both AccessiMind and Jieshuo.
• Next Prayer Live Countdown: Displays the upcoming Salah name, exact time, and remaining hours and minutes directly on the main screen with automatic minute-by-minute updates.
• Hijri Islamic Date: Shows today's Hijri calendar date on both the main menu and the Salah timings screen, saved offline for the entire month.
• Nafl, Sunnah & Makruh Timings: Added Tahajjud (last third of the night), Ishraq, Chasht (Duha), Zawal (Makruh time), and Awwabin timings inside Show Salah Times (works both online and offline).
• One-Tap Share & Copy Salah Timings: Added Share Salah Timings and Copy Salah Timings buttons so you can copy or share today's complete prayer schedule, Nafl/Sunnah timings, and Islamic date in one tap.
• Share Auto-Close Bug Fixed: Fixed the issue where the plugin dialog stayed open after tapping Share Salah Timings.
• Separate What's New & About Sections: Dedicated What's New tab to clearly view version updates and bug fixes.]]

    local tv = TextView(context)
    tv.setText(whatsNewText)
    tv.setTextSize(16)
    tv.setPadding(0, 10, 0, 20)
    tv.setFocusable(true)
    layout.addView(tv)

    local btnBack = Button(context)
    btnBack.setText("[Back]")
    layout.addView(btnBack)

    local dlg = AlertDialog.Builder(context).setTitle("What's New - Version 1.3").setView(scroll).create()
    dlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    dlg.setCancelable(true)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })

    btnBack.setOnClickListener(function()
        dlg.dismiss()
        mainDlg.show()
    end)

    dlg.show()
end

-- Separate About Section (Credits & Overview)
local function showAbout()
    local context = service
    local scroll = ScrollView(context)
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)
    scroll.addView(layout)

    local aboutText = [[Smart Salah Times - Version 1.3

Overview:
Smart Salah Times is an accessible, lightweight Islamic prayer timings and Auto-Azan plugin designed for Jieshuo and AccessiMind Screen Readers. It provides accurate daily prayer schedules, Nafl & Sunnah prayer timings, Hijri calendar dates, automatic location detection, offline monthly caching, and downloadable melodious Azans with global background alerts.

Credits:
Project: Noman Khan
Developed by: All Technology Update]]

    local tv = TextView(context)
    tv.setText(aboutText)
    tv.setTextSize(16)
    tv.setPadding(0, 10, 0, 20)
    tv.setFocusable(true)
    layout.addView(tv)

    local btnBack = Button(context)
    btnBack.setText("[Back]")
    layout.addView(btnBack)

    local dlg = AlertDialog.Builder(context).setTitle("About - Smart Salah Times").setView(scroll).create()
    dlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    dlg.setCancelable(true)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })

    btnBack.setOnClickListener(function()
        dlg.dismiss()
        mainDlg.show()
    end)

    dlg.show()
end

-- Feedback Section
local function showFeedback()
    local context = service
    local scroll = ScrollView(context)
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)
    scroll.addView(layout)

    local tv = TextView(context)
    tv.setText("Feedback & Support\n\nFor help, suggestions, or bug reports, contact Noman Khan (All Technology Update) via WhatsApp below.")
    tv.setTextSize(16)
    tv.setPadding(0, 10, 0, 20)
    tv.setFocusable(true)
    layout.addView(tv)

    local btnContact = Button(context)
    btnContact.setText("Contact via WhatsApp")
    layout.addView(btnContact)

    local btnBack = Button(context)
    btnBack.setText("[Back]")
    layout.addView(btnBack)

    local dlg = AlertDialog.Builder(context).setTitle("Feedback").setView(scroll).create()
    dlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    dlg.setCancelable(true)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })

    btnContact.setOnClickListener(function()
        openUrl("https://wa.me/923145406759", "WhatsApp")
        dlg.dismiss()
        mainDlg.dismiss()
    end)

    btnBack.setOnClickListener(function()
        dlg.dismiss()
        mainDlg.show()
    end)

    dlg.show()
end

local mainLayout = {ListView, id="mainList", layout_width="fill", layout_height="fill"}
mainDlg = LuaDialog(service)
mainDlg.View = loadlayout(mainLayout)
mainDlg.setTitle("Smart Salah Times")
mainDlg.setCanceledOnTouchOutside(false)
mainDlg.setOnKeyListener(DialogInterface.OnKeyListener{
    onKey=function(dialog, keyCode, event)
        if keyCode == 4 and event.getAction() == 1 then
            mainDlg.dismiss()
            return true
        end
        return false
    end
})

updateMainMenu = function()
    local currentCity = getSetting("city", "Scanning...")
    local nextSalahText = getNextPrayerSummary()
    local cached = getTodayTimingsFromCache()
    local hijriText = (cached and cached.Hijri and cached.Hijri ~= "") and cached.Hijri or "Loading Islamic date..."

    local mainItems = {
        "Smart Salah Times",
        "Version 1.3",
        "Developed by All Technology Update",
        "Current City: " .. currentCity,
        "Islamic Date: " .. hijriText,
        nextSalahText,
        "Show Salah Times",
        "Scan Location Again",
        "Settings",
        "Social Media Support",
        "What's New",
        "About",
        "Feedback",
        "[Back]"
    }
    mainList.adapter = SingleLineAdapter(service, String(mainItems))
end

updateMainMenu()
mainDlg.show()

-- Start Background Auto-Azan Service & Live Countdown
startAzanBackgroundService()

-- Auto Location Scan on Launch
scanLocation(function(ok, city, country)
    updateMainMenu()
end)

mainList.onItemClick = function(l, v, pos)
    local txt = tostring(v.Text)
    if txt == "[Back]" then
        mainDlg.dismiss()
    elseif txt == "Show Salah Times" then
        showTimes()
    elseif txt == "Scan Location Again" then
        scanLocation(function(ok, city, country)
            updateMainMenu()
        end)
    elseif txt == "Settings" then
        openSettings()
        mainDlg.hide()
    elseif txt == "Social Media Support" then
        showSocialMedia()
        mainDlg.hide()
    elseif txt == "What's New" then
        showWhatsNew()
        mainDlg.hide()
    elseif txt == "About" then
        showAbout()
        mainDlg.hide()
    elseif txt == "Feedback" then
        showFeedback()
        mainDlg.hide()
    end
end

return true
