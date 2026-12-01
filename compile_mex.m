function success = compile_mex()
% COMPILE_MEX Builds the ultra-fast C MEX mass spectrometry parser from src/.
% Outputs mex_parse_msdata.<mexext> into the root folder next to parse_msdata.m.

    thisDir = fileparts(mfilename('fullpath'));
    origDir = pwd;
    cleanup = onCleanup(@() cd(origDir));
    cd(thisDir);

    % Locate C source files (prefer src/ subfolder, fallback to root)
    srcDir = fullfile(thisDir, 'src');
    if ~isfolder(srcDir) || ~isfile(fullfile(srcDir, 'mex_parse_msdata.c'))
        srcDir = thisDir;
    end

    cMain  = fullfile(srcDir, 'mex_parse_msdata.c');
    cMiniz = fullfile(srcDir, 'miniz.c');
    if ~isfile(cMain) || ~isfile(cMiniz)
        error('compile_mex:MissingSource', ...
            'Could not find mex_parse_msdata.c and miniz.c in "%s".', srcDir);
    end

    fprintf('=======================================================\n');
    fprintf(' Compiling High-Speed C MEX Mass Spectrometry Engine   \n');
    fprintf('=======================================================\n');

    % Check if compiler is configured
    try
        cc = mex.getCompilerConfigurations('C', 'Selected');
    catch
        cc = [];
    end

    if isempty(cc)
        fprintf('\n[!] No C compiler detected in MATLAB.\n');
        if ismac
            fprintf('To enable the <1s C MEX parser on macOS:\n');
            fprintf('  1. Open macOS Terminal and run:  xcode-select --install\n');
            fprintf('  2. Restart MATLAB and re-run compile_mex.\n\n');
        elseif ispc
            fprintf('To enable the <1s C MEX parser on Windows, install MinGW-w64:\n');
            fprintf('  1. In MATLAB Desktop, go to the "Home" tab.\n');
            fprintf('  2. Click "Add-Ons" -> "Get Add-Ons".\n');
            fprintf('  3. Search for "MinGW" and install "MATLAB Support for MinGW-w64 C/C++ Compiler".\n');
            fprintf('  4. Re-run compile_mex after installation.\n\n');
        else
            fprintf('Install gcc / build-essential via your Linux package manager and re-run compile_mex.\n\n');
        end
        success = false;
        return;
    end

    fprintf('Using C Compiler: %s (%s)\n', cc.Name, cc.Version);
    fprintf('Source folder   : %s\n', srcDir);
    fprintf('Output folder   : %s\n', thisDir);

    % Unload any loaded MEX instance from memory before overwriting
    clear mex;
    clear mex_parse_msdata;

    try
        mex('-O', ['-I', srcDir], '-outdir', thisDir, cMain, cMiniz);
        fprintf('\n[OK] Compilation successful! mex_parse_msdata.%s created in root folder.\n', mexext);
        fprintf('parse_msdata will now automatically run the ultra-fast C engine.\n');
        success = true;
    catch ME
        fprintf('\n[X] Compilation failed: %s\n', ME.message);
        success = false;
    end
end
