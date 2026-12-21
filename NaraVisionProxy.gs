/**
 * ═══════════════════════════════════════════════════════════════════════
 * SAIL SAFETY LENS — NARAROUTER VISION PROXY (Apps Script Backend)
 * ═══════════════════════════════════════════════════════════════════════
 *
 * This script acts as a server-side proxy for NaraRouter vision API calls.
 *
 * WHY THIS EXISTS:
 *   router.bynara.id does NOT send CORS headers, so browsers block all
 *   responses from it. This makes NaraRouter completely unusable on web,
 *   even though a valid API key is configured. Apps Script runs server-side
 *   and is not subject to CORS restrictions, so it can call NaraRouter and
 *   relay the result back to the Flutter web app.
 *
 * DEPLOYMENT:
 *   1. Open the separate "Nara Router" Apps Script project — NOT the main
 *      sync/alerts backend. The app keeps the two URLs apart on purpose
 *      (NaraVision.kPrefsProxyUrl); this file lives alongside Main.gs there.
 *   2. Create a new file: NaraVisionProxy.gs
 *   3. Paste this entire code
 *   4. Set Script Properties (Project Settings ⚙ → Script Properties):
 *      - NARA_API_KEY: Your NaraRouter API key (starts with sk-nry-)
 *      - NARA_MODEL (optional): mistral-medium-free (default if unset)
 *        or glm-5.3-flash-free. Any other value is rejected by the app.
 *   5. Deploy → Manage deployments → Edit (pencil) → Version: New version →
 *      Deploy. This keeps the /exec URL unchanged. A brand-new deployment
 *      gives a new URL and breaks NaraVision.defaultProxyUrl in the app.
 *
 * ACTIONS HANDLED:
 *   - analyzeImageNara: Proxy a vision API call to router.bynara.id
 *
 * SECURITY:
 *   - API key is stored in Script Properties, never sent to client
 *   - Only accepts POST requests with valid JSON payloads
 *   - No file storage or external data retention
 *
 * @author SAIL Safety Lens Team
 * @version 1.1
 * @date 2026-12-21
 */

// ═══════════════════════════════════════════════════════════════════════
// CONFIGURATION
// ═══════════════════════════════════════════════════════════════════════

/**
 * Get NaraRouter configuration from Script Properties
 */
function getNaraConfig_() {
  const props = PropertiesService.getScriptProperties();
  return {
    apiKey: props.getProperty('NARA_API_KEY') || '',
    // Used when the client sends no model of its own — which is the normal case
    // for a web device that has never synced its prefs.
    //
    // ★ 2026-12-21: fallback is mistral-medium-free (Free + Vision on Nara's
    // models page). The old fallback, mimo-v2.5-free, is NOT on the Free plan
    // and returned HTTP 402 on every scan. Keep in step with
    // NaraVision.defaultModel in lib/services/nara_vision.dart.
    model: props.getProperty('NARA_MODEL') || 'mistral-medium-free',
  };
}

// ═══════════════════════════════════════════════════════════════════════
// MAIN HANDLER — Add this case to your existing doPost()
// ═══════════════════════════════════════════════════════════════════════

/**
 * Handle NaraRouter vision proxy request.
 * Call this from your existing doPost() function:
 *
 *   function doPost(e) {
 *     const data = JSON.parse(e.postData.contents);
 *     const action = data.action;
 *
 *     // ... your existing actions ...
 *
 *     // NaraRouter vision proxy
 *     if (action === 'analyzeImageNara') return handleAnalyzeImageNara_(data);
 *   }
 */
function handleAnalyzeImageNara_(data) {
  try {
    const config = getNaraConfig_();

    // Validate API key is configured
    if (!config.apiKey || !config.apiKey.startsWith('sk-nry-')) {
      return ContentService.createTextOutput(JSON.stringify({
        ok: false,
        error: 'NaraRouter API key not configured in Script Properties',
        statusCode: 401,
      })).setMimeType(ContentService.MimeType.JSON);
    }

    // Extract request parameters
    const model = data.model || config.model;
    const imageBase64 = data.imageBase64 || '';
    const prompt = data.prompt || '';
    const maxTokens = data.maxTokens || 4096;
    const temperature = data.temperature || 0;
    const topP = data.topP || 1;
    const seed = data.seed || 42;

    if (!imageBase64 || !prompt) {
      return ContentService.createTextOutput(JSON.stringify({
        ok: false,
        error: 'Missing required fields: imageBase64 and prompt',
        statusCode: 400,
      })).setMimeType(ContentService.MimeType.JSON);
    }

    // Build the OpenAI-compatible request body for NaraRouter
    const requestBody = {
      model: model,
      messages: [
        {
          role: 'user',
          content: [
            { type: 'text', text: prompt },
            {
              type: 'image_url',
              image_url: {
                url: 'data:image/jpeg;base64,' + imageBase64
              }
            }
          ]
        }
      ],
      max_tokens: maxTokens,
      temperature: temperature,
      top_p: topP,
      seed: seed,
    };

    // Call NaraRouter API
    const naraUrl = 'https://router.bynara.id/v1/chat/completions';
    const options = {
      method: 'post',
      contentType: 'application/json',
      headers: {
        'Authorization': 'Bearer ' + config.apiKey,
      },
      payload: JSON.stringify(requestBody),
      muteHttpExceptions: true, // We want to see error responses
    };

    Logger.log('NaraVisionProxy: Calling NaraRouter with model: ' + model
        + (data.model ? ' (client-specified)' : ' (server default)'));
    const startTime = Date.now();

    const response = UrlFetchApp.fetch(naraUrl, options);
    const statusCode = response.getResponseCode();
    const responseBody = response.getContentText();

    const elapsed = Date.now() - startTime;
    Logger.log('NaraVisionProxy: Response ' + statusCode + ' in ' + elapsed + 'ms');

    // Return the response to Flutter
    return ContentService.createTextOutput(JSON.stringify({
      ok: statusCode === 200,
      statusCode: statusCode,
      body: responseBody,
      elapsed: elapsed,
    })).setMimeType(ContentService.MimeType.JSON);

  } catch (e) {
    Logger.log('NaraVisionProxy: Exception: ' + e.toString());
    return ContentService.createTextOutput(JSON.stringify({
      ok: false,
      error: e.toString(),
      statusCode: 500,
    })).setMimeType(ContentService.MimeType.JSON);
  }
}

// ═══════════════════════════════════════════════════════════════════════
// INTEGRATION WITH EXISTING doPost() — ADD THIS CASE
// ═══════════════════════════════════════════════════════════════════════

/**
 * ╔══════════════════════════════════════════════════════════════════╗
 * ║  ADD THE FOLLOWING TO YOUR EXISTING doPost() FUNCTION:          ║
 * ╠══════════════════════════════════════════════════════════════════╣
 * ║                                                                  ║
 * ║  // NaraRouter vision proxy                                      ║
 * ║  if (action === 'analyzeImageNara') return handleAnalyzeImageNara_(data); ║
 * ║                                                                  ║
 * ╚══════════════════════════════════════════════════════════════════╝
 */

// ═══════════════════════════════════════════════════════════════════════
// TESTING FUNCTION (Optional — run this from Apps Script editor to test)
// ═══════════════════════════════════════════════════════════════════════

/**
 * Test the NaraRouter proxy with a dummy payload.
 * Run this from the Apps Script editor to verify the setup.
 */
function testNaraVisionProxy() {
  const testData = {
    action: 'analyzeImageNara',
    model: 'mistral-medium-free',
    // Real 32x32 JPEG (blue circle on yellow), ~1.2 KB. Verified 2026-12-21:
    // mistral-medium-free answers 200 with a correct description.
    imageBase64: '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1xeXBkeFxlZ2P/2wBDARESEhgVGC8aGi9jQjhCY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2P/wAARCAAgACADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDsap3+q2Om7ftlykbN0Xkt35wOccHmjV77+zdLuLsLuaNflGMjcTgZ9skV5bc3E13cPPcSGSVzlmPevHyLIv7S5qlSVoLTTds0q1eTRbnp9jrem6hKYrW6R5OykFSfoCBnp2q/XjyO0bq6MVdTlWU4IPqK9L8Nam+q6Ss03+uRjHIcYDEYOfyI/HNa55w+svgq1GTcNnfdP5dBUqvPoyfXbJ9Q0a5toj+8dQVHqQQQPxxivLXRo3ZHUq6nDKwwQfQ17DWTqvh3T9Vl82ZHjm4zJEcFgOxzkfjjPAo4fzyGXqVGsvcbvdbp7fcFWlz6o8yr0nwlp82n6Mq3AKySuZSjDBXIAAP4DP44o07wtpun3AnVZJpFIKGVgdp9QAAPz9K2q1z/AD+njqaw+HXu7tvr5L+v+CqVJxd2f//Z',
    prompt: 'Describe this image in one short sentence.',
    maxTokens: 100,
  };

  const result = handleAnalyzeImageNara_(testData);
  Logger.log('Test result: ' + result.getContent());
}
