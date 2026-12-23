#include "StdAfx.h"

#include <jni.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <mutex>
#include <unistd.h>
#include <limits.h>

#include "../../../Common/StdOutStream.h"

extern "C" void notes7z_set_password(const char* utf8);
extern "C" void notes7z_clear_password();
extern int Main2(int numArgs, char* args[]);
extern CStdOutStream g_StdOut;
extern CStdOutStream g_StdErr;
extern CStdOutStream* g_StdStream;
extern CStdOutStream* g_ErrStream;

static std::mutex g_notes7z_mutex;

static std::string jstringToUtf8(JNIEnv* env, jstring value) {
  if (value == nullptr) return std::string();
  const char* chars = env->GetStringUTFChars(value, nullptr);
  if (chars == nullptr) return std::string();
  std::string result(chars);
  env->ReleaseStringUTFChars(value, chars);
  return result;
}

extern "C" JNIEXPORT jobjectArray JNICALL
Java_com_smelnikowww_music_SevenZipNative_execute(
    JNIEnv* env,
    jclass,
    jobjectArray jArgs,
    jstring jPassword,
    jstring jWorkingDirectory) {
  std::lock_guard<std::mutex> lock(g_notes7z_mutex);

  std::vector<std::string> storage;
  if (jArgs != nullptr) {
    const jsize count = env->GetArrayLength(jArgs);
    storage.reserve(static_cast<size_t>(count));
    for (jsize i = 0; i < count; ++i) {
      auto element = static_cast<jstring>(env->GetObjectArrayElement(jArgs, i));
      storage.push_back(jstringToUtf8(env, element));
      if (element != nullptr) env->DeleteLocalRef(element);
    }
  }
  if (storage.empty()) {
    storage.emplace_back("7zz");
  }
  std::vector<char*> argv;
  argv.reserve(storage.size());
  for (auto& arg : storage) {
    argv.push_back(const_cast<char*>(arg.c_str()));
  }

  if (jPassword == nullptr) {
    notes7z_set_password(nullptr);
  } else {
    const std::string password = jstringToUtf8(env, jPassword);
    notes7z_set_password(password.c_str());
  }

  char previousCwd[PATH_MAX];
  bool changedCwd = false;
  const std::string workDir = jstringToUtf8(env, jWorkingDirectory);
  if (!workDir.empty()) {
    if (getcwd(previousCwd, sizeof(previousCwd)) != nullptr && chdir(workDir.c_str()) == 0) {
      changedCwd = true;
    }
  }

  char* outBuffer = nullptr;
  size_t outSize = 0;
  char* errBuffer = nullptr;
  size_t errSize = 0;
  FILE* outStream = open_memstream(&outBuffer, &outSize);
  FILE* errStream = open_memstream(&errBuffer, &errSize);
  if (outStream == nullptr || errStream == nullptr) {
    if (outStream != nullptr) fclose(outStream);
    if (errStream != nullptr) fclose(errStream);
    free(outBuffer);
    free(errBuffer);
    if (changedCwd) chdir(previousCwd);
    notes7z_clear_password();
    env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), "open_memstream failed");
    return nullptr;
  }

  g_StdOut.SetStream(outStream);
  g_StdErr.SetStream(errStream);
  g_StdStream = &g_StdOut;
  g_ErrStream = &g_StdErr;

  int exitCode = 0;
  try {
    exitCode = Main2(static_cast<int>(argv.size()), argv.data());
  } catch (...) {
    exitCode = 2;
    fputs("\nERROR: 7z failed with an internal error\n", errStream);
  }

  fflush(outStream);
  fflush(errStream);
  std::string outText(outBuffer != nullptr ? outBuffer : "", outSize);
  std::string errText(errBuffer != nullptr ? errBuffer : "", errSize);

  g_StdOut.SetStream(stdout);
  g_StdErr.SetStream(stderr);
  g_StdStream = &g_StdOut;
  g_ErrStream = &g_StdErr;

  fclose(outStream);
  fclose(errStream);
  free(outBuffer);
  free(errBuffer);

  if (changedCwd) chdir(previousCwd);
  notes7z_clear_password();

  jclass stringClass = env->FindClass("java/lang/String");
  jobjectArray result = env->NewObjectArray(3, stringClass, nullptr);
  jstring jCode = env->NewStringUTF(std::to_string(exitCode).c_str());
  jstring jOut = env->NewStringUTF(outText.c_str());
  jstring jErr = env->NewStringUTF(errText.c_str());
  env->SetObjectArrayElement(result, 0, jCode);
  env->SetObjectArrayElement(result, 1, jOut);
  env->SetObjectArrayElement(result, 2, jErr);
  env->DeleteLocalRef(jCode);
  env->DeleteLocalRef(jOut);
  env->DeleteLocalRef(jErr);
  return result;
}
