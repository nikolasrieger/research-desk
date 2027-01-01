import Foundation

/// The same dependency collector runs locally and on the SSH host. It never walks the project tree.
enum TeXDependencies {
    static let script = #"""
import os,sys,re,tarfile
requested_root=os.path.abspath(os.path.expanduser(sys.argv[1]))
requested_path=os.path.abspath(os.path.expanduser(sys.argv[2]))
if os.path.commonpath([requested_root,requested_path])!=requested_root:
    sys.exit('TeX source is outside the project folder.')
root=os.path.realpath(requested_root)
p=os.path.join(root,os.path.relpath(requested_path,requested_root))
if os.path.commonpath([root,os.path.realpath(p)])!=root or not os.path.isfile(p):
    sys.exit('TeX source is unavailable or outside the project folder.')
main_dir=os.path.dirname(p)
files={}
pending=[]
scanned=set()
macros={'\\jobname':os.path.splitext(os.path.basename(p))[0]}
graphics=[]
input_dirs=[]
total=0
text_extensions={'.tex','.ltx','.sty','.cls','.clo','.cfg','.def','.fd','.bbx','.cbx','.lbx','.bbl','.tikz','.pgf','.dtx','.ins'}
graphic_extensions=['.pdf','.png','.jpg','.jpeg','.eps','.ps','.svg','.mps','.tikz','.pgf']

def expand(value):
    value=value.strip().strip('"')
    for _ in range(12):
        previous=value
        value=re.sub(r'\\[A-Za-z@]+',lambda match:macros.get(match.group(0),match.group(0)),value)
        if previous==value: break
    return value.replace('\\_','_').replace('\\%','%').replace('\\ ',' ')

def add(path,context):
    global total
    path=os.path.abspath(path)
    resolved=os.path.realpath(path)
    if not os.path.isfile(resolved): return False
    if os.path.commonpath([root,path])!=root or os.path.commonpath([root,resolved])!=root:
        sys.exit('Referenced TeX input is outside the project folder: '+path)
    relative=os.path.relpath(path,root)
    if relative not in files:
        size=os.path.getsize(resolved)
        total+=size
        files[relative]=(resolved,size)
        if total>200000000 or len(files)>10000:
            sys.exit('Referenced TeX dependencies exceed the transfer limit: '+str(len(files))+' files, '+str(round(total/1000000,1))+' MB. Last dependency: '+relative+'. Limits apply to the referenced bundle, not just the main TeX file.')
    if os.path.splitext(path)[1].lower() in text_extensions or not os.path.splitext(path)[1]:
        if (path,context) not in scanned: pending.append((path,context))
    return True

def resolve(value,extensions,current,context,extra=()):
    name=expand(value)
    if not name or '\\' in name or '#' in name or re.match(r'^[A-Za-z][A-Za-z0-9+.-]*://',name): return False
    names=[name]+[name+ext for ext in extensions] if not os.path.splitext(name)[1] else [name]
    bases=[context,os.path.dirname(current)]+list(extra)+input_dirs+[root]
    for base in dict.fromkeys(bases):
        for candidate in names:
            path=os.path.normpath(os.path.join(base,candidate))
            if os.path.isfile(path): return add(path,context)
    return False

commands={
    'input':['.tex'], 'include':['.tex'], 'subfile':['.tex'], 'subfileinclude':['.tex'],
    'InputIfFileExists':['.tex'], 'IfFileExists':['.tex'], 'loadglsentries':['.tex'],
    'externaldocument':['.aux'],
    'bibliography':['.bib'], 'addbibresource':['.bib'], 'bibliographystyle':['.bst'],
    'documentclass':['.cls'], 'LoadClass':['.cls'], 'LoadClassWithOptions':['.cls'],
    'usepackage':['.sty'], 'RequirePackage':['.sty'], 'RequirePackageWithOptions':['.sty'],
    'includegraphics':graphic_extensions, 'includepdf':['.pdf'],
    'lstinputlisting':[], 'verbatiminput':[], 'VerbatimInput':[],
    'RequireBibliographyStyle':['.bbx'], 'RequireCitationStyle':['.cbx'],
    'pgfplotstableread':[], 'pgfplotstabletypeset':[], 'csvreader':[], 'csvautotabular':[], 'csvautolongtable':[],
    'setmainfont':['.otf','.ttf'], 'setsansfont':['.otf','.ttf'], 'setmonofont':['.otf','.ttf'], 'fontspec':['.otf','.ttf'],
}
pattern=re.compile(r'\\('+ '|'.join(sorted(commands,key=len,reverse=True))+r')\*?\s*(?:\[[^\]]*\]\s*)*\{([^{}]*)\}')
unresolved=[]
add(p,main_dir)
while pending or unresolved:
    while pending:
        current,context=pending.pop()
        if (current,context) in scanned: continue
        scanned.add((current,context))
        with open(current,encoding='utf-8',errors='replace') as handle: text=handle.read()
        text=re.sub(r'\\begin\{(verbatim\*?|lstlisting|minted|comment)\}[\s\S]*?\\end\{\1\}','',text)
        text=re.sub(r'(?m)(?<!\\)%.*$','',text)
        for match in re.finditer(r'\\(?:newcommand|renewcommand|providecommand)\*?\s*\{(\\[A-Za-z@]+)\}\s*\{([^{}]*)\}|\\(?:def|gdef)\s*(\\[A-Za-z@]+)\s*\{([^{}]*)\}',text):
            key=match.group(1) or match.group(3); value=match.group(2) if match.group(1) else match.group(4)
            if '#' not in value: macros[key]=value
        for match in re.finditer(r'\\graphicspath\s*\{((?:\s*\{[^{}]*\})+)\}',text):
            for name in re.findall(r'\{([^{}]*)\}',match.group(1)):
                value=expand(name)
                if '\\' not in value:
                    graphics.append(os.path.normpath(os.path.join(context,value)))
        for match in re.finditer(r'\\(?:def|gdef)\s*\\input@path\s*\{((?:\s*\{[^{}]*\})+)\}',text):
            for name in re.findall(r'\{([^{}]*)\}',match.group(1)):
                input_dirs.append(os.path.normpath(os.path.join(context,expand(name))))
        for match in pattern.finditer(text):
            command,value=match.groups()
            values=value.split(',') if command in ('bibliography','usepackage','RequirePackage','RequirePackageWithOptions') else [value]
            for name in values:
                args=(name,commands[command],current,context,tuple(graphics) if command=='includegraphics' else ())
                if not resolve(*args): unresolved.append(args)
        for match in re.finditer(r'\\input\s+(?!\{)([^\s%{}]+)',text):
            args=(match.group(1),['.tex'],current,context,())
            if not resolve(*args): unresolved.append(args)
        for match in re.finditer(r'\\(?:subimport|import|inputfrom|includefrom)\*?\s*\{([^{}]*)\}\s*\{([^{}]*)\}',text):
            directory,name=match.groups()
            imported=os.path.normpath(os.path.join(context,expand(directory)))
            resolve(name,['.tex'],current,imported)
        for match in re.finditer(r'\\(?:inputminted|DTLloaddb)(?:\[[^\]]*\]\s*)?\s*\{[^{}]*\}\s*\{([^{}]*)\}',text):
            resolve(match.group(1),[],current,context)
        for match in re.finditer(r'\\addplot(?:3)?\+?(?:\s*\[[^\]]*\])?\s*(?:table|file)(?:\s*\[[^\]]*\])?\s*\{([^{}]*)\}',text):
            resolve(match.group(1),[],current,context)
    remaining=[]
    for args in unresolved:
        if not resolve(*args): remaining.append(args)
    if not pending: break
    unresolved=remaining

with tarfile.open(fileobj=sys.stdout.buffer,mode='w|gz',dereference=True) as archive:
    for relative,(resolved,size) in sorted(files.items()):
        if os.path.isabs(relative) or '..' in relative.split(os.sep): sys.exit('Invalid dependency path')
        info=tarfile.TarInfo(relative); info.size=size; info.mode=0o600
        with open(resolved,'rb') as handle: archive.addfile(info,handle)
"""#
}
