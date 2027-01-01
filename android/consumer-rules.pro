-keep class science.kybos.libeeg.AthenaNative { *; }
-keep interface science.kybos.libeeg.AthenaNative$Samples { *; }
-keepclassmembers class * implements science.kybos.libeeg.AthenaNative$Samples {
    public void block(int, int, int, int[]);
}
