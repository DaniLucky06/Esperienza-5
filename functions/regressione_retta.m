function [fit_out] = regressione_retta(x, y, dy, varargin)
% function [fit_out] = regressione_retta (x, y, dy, varargin)
% 
% regressione_retta returns least squares fit parameters for model y = m*x + b.
%
% [fit_out] = regressione_retta(x, y, dy, varargin)
% [fit_out] = regressione_retta(x, y, [], varargin)
% [fit_out] = regressione_retta(x, y, dy, 'dx', dx)
%
% Where the inputs are:
% x  a column vector of data of the independent physical quantity
% y  a column vector of data of the dependent physical quantity
% dy a column vector of uncertainty of the independent physical quantity (can be [] for no errors)
%
% The output (fit_out) is a struct with fields: 
% m, dm     fitted line slope and its uncertainty
% b, db     fitted line y-axis intercept and its uncertainty
% C     covariance matrix for parameters (in order b,m)
% chi2  fit reduced chi2, normalized per degree of freedom
% dof   fit degrees of freedom (N pts -2)
% 
%
% Note: x and y have same number elements, arranged as column vectors
% dy must have the same number of elements of y, or 1 (same error for all points), or none
%
% If errors dy are empty, regressione_lineare gives equal weight to all points and
% estimates the parameters uncertainties based on the assumption that chi^2 = 1
%
% Optional parameters are:
%
% 'dx'      a column vector or single value (assumed equal on all points)
%       of x errors. if included fit is iterated a second time incorporating x errors
%       into y errors based on first estimate of slope.  
% 'plt'    provide plots (data and model, then fit residuals) 
% 'notalk' remove text summary of fit output 
%
% aggiornato 12/10/2025 wjwiv, help più chiaro sull'uso column vector
% (provato ma non all'infinito, potrebbe aver bisogno di un v2)

  
  % Default quantities
  dx = [];
  noerrors    = false;
  talk = true;
  res_plot = false;
  
  % Check we have vectors or columns
  if ~isvector(x) || ~isvector(y)
    error('Error: this function only works with vectors or scalars.');
  end
  
  % If the user did not include dy, set it to empty
  if ~exist('dy', 'var')
    dy = [];
  end
  
  if numel(dy) == 1
    dy = dy * ones(size(y));
  end
  
  if isempty(dy)
    noerrors = true;
  end
  
  % Number of points
  N = numel(x);
  
  % Search for optional arguments
  if ~isempty(varargin)
      jj = 1;
      while jj <= length(varargin)
          switch lower(varargin{jj})
              case 'dx'
                  dx = cell2mat(varargin(jj+1));
                  jj = jj + 1;
% non necessario, argomenti sono inseriti come column vector
%                   if isrow(dx)
%                       dx  =  dx';
%                   end
                  if numel(dx) == 1
                      dx = dx * ones(size(y));
                  end
              case 'notalk'
                  talk = false;
              case 'plt'
                  res_plot = true;
              otherwise
                  disp(['Unknown option ' num2str(varargin{jj}) '']);
          end
          jj = jj+1;
      end
  end
  
  % Prepare the vector of weights
  if noerrors
    wt = ones(size(x));
  else
    wt = 1./(dy.^2);
  end
  
  % Compose the ingredients for the textbook LSQ solution for linear model
  Sw  = sum(wt);
  Sx  = sum(x .* wt);
  Sx2 = sum(x.^2 .* wt);
  Sy  = sum(y .* wt);
  sxy = sum(x .* y .* wt);
  Delta = Sw*Sx2 - Sx.^2;
  
  % Calculate the linear fit coefficients using the textbook LSQ solution for linear model
  m = (Sw * sxy - Sx * Sy) / Delta;
  b = (Sx2 * Sy - Sx * sxy) / Delta;
  
  % Calculate the number of degrees of freedom (fit has 2 parameters)
  dof = N - 2;
  
  if noerrors
    % The user did not provide dy errors
    % assign the reduced chi^2 a value of 1
    % estimate 'a posteriori' the data uncertainty
    % has some meaning only if one assumes a "good fit" with uncorrelated
    % errors    
    chi2 = 1;
    dy_post = sqrt(sum(1 / dof .* (y - (m.*x + b)).^2)) .* ones(size(y));
    
    % call the routine using these estimated uncertainties
    if talk
        disp([' Senza errori a priori, supporre un buon fit']);
        out = regressione_retta(x, y, dy_post);
    else
        out = regressione_retta(x, y, dy_post,'notalk');
    end
    
    m  = out.m;
    b  = out.b;
    dm = out.dm;
    db = out.db;
    C  = out.C;
    
  else
   % based on user provided dy errors
    dm = sqrt(Sw / Delta);
    db = sqrt(Sx2 / Delta);
    
    % estimate the reduced chi^2
    chi2 = sum((y - (m*x + b)).^2 .* wt) / dof;
    
    % calculate the linear fit coefficients covariance matrix
    C = (1 / Delta) .* [Sx2 -Sx; -Sx Sw];

  if talk
      disp([' ********************************************************* ']);
      disp([' Regressione y = m*x + b ']);
      disp(['     m = ' num2str(m) ' +/- ' num2str(dm) ]);
      disp(['     b = ' num2str(b) ' +/- ' num2str(db) ]);
      disp(['     chi^2 (ridotto) = ' num2str(chi2) ' (' int2str(dof) ' DOF)']);
      disp(['     ']);
      disp([' ********************************************************* '])
  end

    % estimate the contribution of the uncertainties along x, if any
    if ~isempty(dx)
      % propagate the dx errors via the first parameter estimates
      dy_est = sqrt(dy.^2 + (m .* dx).^2);
      
      % re-call the routine using these updated uncertainties
      if talk 
          disp(['  Girare una seconda volta con errori in x:']);
          out = regressione_retta(x, y, dy_est);
      else
          out = regressione_retta(x, y, dy_est,'notalk');
      end
      m    = out.m;
      b    = out.b;
      dm   = out.dm;
      db   = out.db;
      C    = out.C;
      chi2 = out.chi2;     
    end  
  end
  
% Prepare the outputs
 fit_out = struct(...
    'm', m, ...
    'b', b, ...
    'dm', dm, ...
    'db', db, ...
    'C',  C, ...
    'chi2', chi2, ...
    'dof',  dof ...
    );

% plotting time ... 
if res_plot
    % generate line from model
    DX = max(x) - min(x);
    x_mod = min(x)-0.05*DX + 1.1*DX*[0 1]';
    y_mod = fit_out.b + fit_out.m*x_mod;
    y_res = y - (fit_out.b + fit_out.m*x);

    fig_num = figure();
    fsize = 16; 
    ax_top = axes('position',[.15 .45 .75 .45]);
    ax_bot = axes('position',[.15 .15 .75 .23]);

    % data plot
    axes(ax_top);
    p = plot(x_mod,y_mod,'b');
    set(p,'color',[0.8 0.8 1]);
    grid on;
    hold on;
    if noerrors
        p = plot(x,y,'b.');
        set(p,'Color',[0.8 0.8 1]);
    elseif exist('dx')
        errorbar(x,y,dy,dy,dx,dx,'marker','.','color','b','linestyle','none','CapSize',0);
    else
        errorbar(x,y,dy,'marker','.','color','b','linestyle','none','CapSize',0);
    end
    ylabel('y');
    xlim([min(x)-0.06*DX max(x)+0.06*DX]);
    set(gca,'xticklabel','','fontsize',fsize);

    % residuals plot
    axes(ax_bot);
    if noerrors
        %
    elseif exist('dy_est')
        errorbar(x,y_res,dy_est,'marker','.','color','b','linestyle','none','CapSize',0);
    else
        errorbar(x,y_res,dy,'marker','.','color','b','linestyle','none','CapSize',0);
    end
    grid on;
    ylabel('residui y');
    xlabel ('x'); 
    set(gca,'fontsize',fsize);
    xlim([min(x)-0.06*DX max(x)+0.06*DX]);
end


end



