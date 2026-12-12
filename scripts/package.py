import pathlib, plistlib, subprocess, shutil, json, os
root=pathlib.Path(__file__).resolve().parent.parent
app=root/'dist/Otherform.app'
services=[]
for title,target in [('Convert with Otherform…',''),('To PNG','png'),('To JPEG','jpg'),('To WebP','webp'),('To MP4','mp4'),('To MP3','mp3'),('To PDF','pdf')]:
    services.append({'NSMenuItem':{'default': 'Otherform/'+title}, 'NSMessage':'convertService','NSPortName':'Otherform','NSSendTypes':['public.file-url','NSFilenamesPboardType'],'NSRequiredContext':{'NSApplicationIdentifier':'com.apple.finder'},'NSUserData':target})
info={'CFBundleIdentifier':'dev.otherform.app','CFBundleName':'Otherform','CFBundleDisplayName':'Otherform','CFBundleExecutable':'Otherform','CFBundleIconFile':'AppIcon','CFBundleIconName':'AppIcon','CFBundlePackageType':'APPL','CFBundleShortVersionString':'2.2.0','CFBundleVersion':'6','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'NSServices':services,'CFBundleURLTypes':[{'CFBundleURLName':'dev.otherform.convert','CFBundleURLSchemes':['otherform']}], 'CFBundleDocumentTypes':[{'CFBundleTypeName':'Convertible file','CFBundleTypeRole':'Viewer','LSHandlerRank':'Alternate','LSItemContentTypes':['public.data','public.image','public.movie','public.audio','com.adobe.pdf','public.text']}]}
if os.environ.get('OTHERFORM_UPDATE_KEY'):
    info['OtherformUpdateKey'] = os.environ['OTHERFORM_UPDATE_KEY']
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
ext={'CFBundleIdentifier':'dev.otherform.app.finder','CFBundleName':'Otherform Finder','CFBundleDisplayName':'Otherform Finder','CFBundleExecutable':'OtherformFinder','CFBundlePackageType':'XPC!','CFBundleShortVersionString':'2.2.0','CFBundleVersion':'6','LSMinimumSystemVersion':'14.0','NSExtension':{'NSExtensionAttributes':{},'NSExtensionPointIdentifier':'com.apple.FinderSync','NSExtensionPrincipalClass':'OtherformFinder'}}
(app/'Contents/PlugIns/OtherformFinder.appex/Contents/Info.plist').write_bytes(plistlib.dumps(ext))
