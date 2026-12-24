# F-11: project ProGuard/R8 rules for release builds.
#
# Flutter and plugin AARs ship their own consumer rules. Add app-specific keep
# rules here only if a release build reveals a missing class at runtime
# (for example an AAR that uses reflection without consumer rules).
